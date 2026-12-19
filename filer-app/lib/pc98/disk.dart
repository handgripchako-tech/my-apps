// PC-98 ディスクイメージ (HDI / FDI / D88 / NFD / NHD / 生イメージ) と FAT12/16 の解析。
// test/disk.js で検証済みのロジックを Dart に移したもの。
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'sjis.dart';

const List<int> _secSizes = [128, 256, 512, 1024, 2048, 4096];

int _u16(Uint8List b, int o) => b[o] | (b[o + 1] << 8);
int _u32(Uint8List b, int o) =>
    (b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24)) & 0xFFFFFFFF;

// ---------------------------------------------------------------- ByteSource

abstract class ByteSource {
  int get length;

  /// off から len バイト読む。範囲外は 0 で埋めて必ず len バイト返す。
  Uint8List read(int off, int len);

  /// off へ data を書く（書き込み不可の元なら例外）。
  void write(int off, Uint8List data);

  void close();
}

class FileSource implements ByteSource {
  final RandomAccessFile raf;
  @override
  final int length;
  FileSource(this.raf, this.length);

  @override
  Uint8List read(int off, int len) {
    final out = Uint8List(len);
    if (off < 0 || off >= length || len <= 0) return out;
    final n = math.min(len, length - off);
    raf.setPositionSync(off);
    final got = raf.readSync(n);
    out.setRange(0, got.length, got);
    return out;
  }

  @override
  void write(int off, Uint8List data) =>
      throw const FormatException('このイメージは書き込みできません');

  @override
  void close() => raf.closeSync();
}

class MemSource implements ByteSource {
  final Uint8List buf;
  MemSource(this.buf);

  @override
  void close() {}

  @override
  void write(int off, Uint8List data) {
    if (off < 0 || off + data.length > buf.length) {
      throw const FormatException('イメージの範囲外には書き込めません');
    }
    buf.setRange(off, off + data.length, data);
  }

  @override
  int get length => buf.length;

  @override
  Uint8List read(int off, int len) {
    final out = Uint8List(len);
    if (off < 0 || off >= buf.length || len <= 0) return out;
    final n = math.min(len, buf.length - off);
    out.setRange(0, n, buf, off);
    return out;
  }
}

class SubSource implements ByteSource {
  final ByteSource base;
  final int offset;
  @override
  final int length;
  SubSource(this.base, this.offset, this.length);

  @override
  void close() => base.close();

  @override
  void write(int off, Uint8List data) {
    if (off < 0 || off + data.length > length) {
      throw const FormatException('イメージの範囲外には書き込めません');
    }
    base.write(offset + off, data);
  }

  @override
  Uint8List read(int off, int len) {
    final out = Uint8List(len);
    if (off < 0 || off >= length || len <= 0) return out;
    final n = math.min(len, length - off);
    out.setRange(0, n, base.read(offset + off, n));
    return out;
  }
}

// ---------------------------------------------------------------------- Disk

class Disk {
  final String format; // HDI / FDI / D88 / NFD / NHD / RAW
  final ByteSource src; // ヘッダを除いたデータ部
  final int sectorSize;
  final int sectors; // 1トラックあたり (不明なら0)
  final int heads;
  final int cylinders;
  final bool isHdd;

  /// ファイル全体（ヘッダ込み）。メモリ上にあって編集できるときだけ非 null。
  Uint8List? image;

  /// 編集して未保存の変更があるか
  bool modified = false;

  bool get writable => image != null;

  Disk(this.format, this.src, this.sectorSize, this.sectors, this.heads,
      this.cylinders, this.isHdd);

  void close() => src.close();

  String get geometry => sectors > 0
      ? '$cylinders cyl x $heads head x $sectors sec x $sectorSize byte'
      : '$sectorSize byte/sector (ジオメトリ不明)';
}

Disk _parseAnex(ByteSource f, String format) {
  final h = f.read(0, 32);
  // HDI/FDI 共通: +8 ヘッダ長, +16 セクタ長, +20 sec, +24 head, +28 cyl
  const base = 4;
  final headSize = _u32(h, 4 + base);
  final secSize = _u32(h, 12 + base);
  final sectors = _u32(h, 16 + base);
  final heads = _u32(h, 20 + base);
  final cyl = _u32(h, 24 + base);
  if (!_secSizes.contains(secSize)) {
    throw FormatException('ヘッダのセクタサイズが不正です ($secSize)');
  }
  if (sectors < 1 ||
      sectors > 255 ||
      heads < 1 ||
      heads > 255 ||
      cyl < 1 ||
      cyl > 65535) {
    throw FormatException('ヘッダのジオメトリが不正です ($cyl/$heads/$sectors)');
  }
  if (headSize < 28 || headSize > f.length) {
    throw FormatException('ヘッダサイズが不正です ($headSize)');
  }
  return Disk(format, SubSource(f, headSize, f.length - headSize), secSize,
      sectors, heads, cyl, format == 'HDI');
}

class _D88Sec {
  final int r;
  final Uint8List data;
  _D88Sec(this.r, this.data);
}

Disk _parseD88(ByteSource f) {
  final hdr = f.read(0, 0x2B0);
  final diskSize = _u32(hdr, 0x1C);
  final limit = (diskSize > 0 && diskSize <= f.length) ? diskSize : f.length;
  final tracks = <List<_D88Sec>>[];
  var lastNonEmpty = -1;
  var secSize = 0;
  var spt = 0;
  for (var t = 0; t < 164; t++) {
    final off = _u32(hdr, 0x20 + t * 4);
    final secs = <_D88Sec>[];
    if (off != 0 && off + 16 <= limit) {
      var pos = off;
      var nsec = -1;
      var i = 0;
      while (pos + 16 <= limit && (nsec < 0 || i < nsec)) {
        final sh = f.read(pos, 16);
        if (nsec < 0) nsec = _u16(sh, 4);
        if (nsec == 0 || nsec > 64) break;
        final size = _u16(sh, 14);
        if (size == 0 || size > 8192 || pos + 16 + size > limit) break;
        secs.add(_D88Sec(sh[2], f.read(pos + 16, size)));
        pos += 16 + size;
        i++;
      }
    }
    if (secs.isNotEmpty) {
      lastNonEmpty = t;
      if (secSize == 0) {
        secSize = secs[0].data.length;
        spt = secs.length;
      }
    }
    tracks.add(secs);
  }
  if (lastNonEmpty < 0) {
    throw const FormatException('D88 にセクタがありません');
  }
  return _flatten('D88', tracks, lastNonEmpty, secSize, spt);
}

/// トラックごとのセクタを R 順に並べて、ふつうのイメージにする
Disk _flatten(String format, List<List<_D88Sec>> tracks, int lastNonEmpty, int secSize, int spt) {
  final flat = BytesBuilder(copy: false);
  var lastLen = 0;
  for (var t = 0; t <= lastNonEmpty; t++) {
    final secs = tracks[t];
    if (secs.isEmpty) {
      flat.add(Uint8List(lastLen));
      continue;
    }
    secs.sort((a, b) => a.r.compareTo(b.r));
    var len = 0;
    for (final s in secs) {
      flat.add(s.data);
      len += s.data.length;
    }
    lastLen = len;
  }
  return Disk(format, MemSource(flat.takeBytes()), secSize, spt, 2,
      (lastNonEmpty + 2) ~/ 2, false);
}

// ------------------------------------------------------- T98-Next (NFD / NHD)

bool _sig(Uint8List h, String s) {
  if (h.length < s.length) return false;
  for (var i = 0; i < s.length; i++) {
    if (h[i] != s.codeUnitAt(i)) return false;
  }
  return true;
}

/// T98-Next のフロッピーイメージ。R0（目次が固定）と R1（トラックごとに目次）の2種類。
Disk _parseNfd(ByteSource f) {
  final len = f.length;
  final h = f.read(0, len < 0x120 + 163 * 26 * 16 + 0x10 ? len : 0x120 + 163 * 26 * 16 + 0x10);
  final r1 = _sig(h, 'T98FDDIMAGE.R1');
  if (!r1 && !_sig(h, 'T98FDDIMAGE.R0')) {
    throw const FormatException('NFD の印がありません');
  }
  final headSize = _u32(h, 0x110);
  final tracks = <List<_D88Sec>>[];
  var lastNonEmpty = -1, secSize = 0, spt = 0;
  void done(int t, List<_D88Sec> secs) {
    tracks.add(secs);
    if (secs.isEmpty) return;
    lastNonEmpty = t;
    if (secSize == 0) {
      secSize = secs[0].data.length;
      spt = secs.length;
    }
  }

  if (!r1) {
    // 163トラック x 26セクタの目次。中身はヘッダの後ろに順番に並ぶ。
    var pos = headSize;
    for (var t = 0; t < 163; t++) {
      final secs = <_D88Sec>[];
      for (var i = 0; i < 26; i++) {
        final e = 0x120 + (t * 26 + i) * 16;
        if (e + 16 > h.length) break;
        final c = h[e], r = h[e + 2], n = h[e + 3];
        if (c == 0xFF || r == 0 || n > 7) continue;
        final size = 128 << n;
        if (pos + size > len) break;
        secs.add(_D88Sec(r, f.read(pos, size)));
        pos += size;
      }
      done(t, secs);
    }
  } else {
    for (var t = 0; t < 164; t++) {
      final off = _u32(h, 0x120 + t * 4);
      final secs = <_D88Sec>[];
      if (off != 0 && off + 16 <= len) {
        final th = f.read(off, 16);
        final ns = _u16(th, 0), nd = _u16(th, 2);
        if (ns <= 64 && nd <= 256) {
          final ids = f.read(off + 16, (ns + nd) * 16 <= len - off - 16 ? (ns + nd) * 16 : 0);
          var pos = off + 16 + (ns + nd) * 16;
          for (var i = 0; i < ns && (i + 1) * 16 <= ids.length; i++) {
            final e = i * 16;
            final r = ids[e + 2], n = ids[e + 3], retry = ids[e + 10];
            if (n > 7) break;
            final size = 128 << n;
            if (pos + size > len) break;
            secs.add(_D88Sec(r, f.read(pos, size)));
            pos += size * (1 + retry);
          }
        }
      }
      done(t, secs);
    }
  }
  if (lastNonEmpty < 0) {
    throw const FormatException('NFD にセクタがありません');
  }
  return _flatten('NFD', tracks, lastNonEmpty, secSize, spt);
}

/// T98-Next のハードディスクイメージ
Disk _parseNhd(ByteSource f) {
  final h = f.read(0, 0x200 <= f.length ? 0x200 : f.length);
  if (!_sig(h, 'T98HDDIMAGE.R0')) {
    throw const FormatException('NHD の印がありません');
  }
  final headSize = _u32(h, 0x110);
  final cyl = _u32(h, 0x114);
  final heads = _u16(h, 0x118);
  final sectors = _u16(h, 0x11A);
  final secSize = _u16(h, 0x11C);
  if (!_secSizes.contains(secSize) || headSize < 0x120 || headSize > f.length) {
    throw const FormatException('NHD のヘッダが不正です');
  }
  return Disk('NHD', SubSource(f, headSize, f.length - headSize), secSize, sectors, heads, cyl, true);
}

/// これより大きいイメージはメモリに載せず、読み取り専用で開く
const int _maxEditable = 160 * 1024 * 1024;

/// path のイメージを開く。形式は拡張子と中身から判定。
/// HDI / FDI / 生イメージはメモリに読み込み、編集できる状態で返す。
Disk openDisk(String path) {
  final file = File(path);
  final name = path.split('/').last.toLowerCase();
  final ext = name.contains('.') ? name.split('.').last : '';
  final isD88 = const ['d88', '88d', 'd98', '98d', 'd68'].contains(ext);

  ByteSource f;
  Uint8List? image;
  if (!isD88 && file.lengthSync() <= _maxEditable) {
    image = file.readAsBytesSync();
    f = MemSource(image);
  } else {
    final raf = file.openSync();
    f = FileSource(raf, raf.lengthSync());
  }
  try {
    if (ext == 'hdi') return _parseAnex(f, 'HDI')..image = image;
    if (ext == 'fdi') return _parseAnex(f, 'FDI')..image = image;
    if (ext == 'nhd') return _parseNhd(f)..image = image;
    if (ext == 'nfd') {
      final d = _parseNfd(f);
      f.close(); // NFD も全部メモリに展開済み（読み取り専用）
      return d;
    }
    if (isD88) {
      final d = _parseD88(f);
      f.close(); // D88 は全部メモリに展開済み（読み取り専用）
      return d;
    }
  } catch (_) {
    f.close();
    rethrow;
  }
  // 生イメージ (hdm, dsk, img, xdf, dup, tfd ...)
  var ss = 512, spt = 0, heads = 0, cyl = 0;
  switch (f.length) {
    case 1261568:
      ss = 1024; spt = 8; heads = 2; cyl = 77;
      break;
    case 1228800:
      ss = 512; spt = 15; heads = 2; cyl = 80;
      break;
    case 737280:
      ss = 512; spt = 9; heads = 2; cyl = 80;
      break;
    case 1474560:
      ss = 512; spt = 18; heads = 2; cyl = 80;
      break;
  }
  return Disk('RAW', f, ss, spt, heads, cyl, false)..image = image;
}

// ----------------------------------------------------------------------- FAT

class DirEntry {
  final String name;
  final bool isDir;
  final int attr;
  final int cluster;
  final int size;
  final DateTime? time;

  /// このエントリ自身が置かれている位置（src 上のオフセット）と、親フォルダのクラスタ（0=ルート）
  final int entryOff;
  final int parent;
  DirEntry(this.name, this.isDir, this.attr, this.cluster, this.size, this.time,
      {this.entryOff = -1, this.parent = 0});
}

class _Own {
  final int prev; // 前のクラスタ（-1 なら、エントリが直接指す先頭）
  final DirEntry entry;
  const _Own(this.prev, this.entry);
}

class Fat {
  final ByteSource src;
  final int start;
  final int bps, spc, reserved, nfats, rootEntries, spf, total, media;
  final int rootSectors, clusters, bits;
  final int rootOffset, dataOffset;
  final Uint8List fat;
  String label = '';
  // 起動セクタに BPB が無く、FAT の並びから推測して開いたとき true
  bool guessed = false;

  Fat._(
      this.src,
      this.start,
      this.bps,
      this.spc,
      this.reserved,
      this.nfats,
      this.rootEntries,
      this.spf,
      this.total,
      this.media,
      this.rootSectors,
      this.clusters,
      this.bits,
      this.rootOffset,
      this.dataOffset,
      this.fat);

  static Fat? tryParse(ByteSource src, int start) {
    if (start < 0 || start + 512 > src.length) return null;
    final b = src.read(start, 512);
    final bps = _u16(b, 0x0B);
    final spc = b[0x0D];
    final res = _u16(b, 0x0E);
    final nf = b[0x10];
    final rootEnt = _u16(b, 0x11);
    final t16 = _u16(b, 0x13);
    final media = b[0x15];
    final spf = _u16(b, 0x16);
    final t32 = _u32(b, 0x20);
    if (!_secSizes.contains(bps)) return null;
    if (spc < 1 || spc > 128 || (spc & (spc - 1)) != 0) return null;
    if (res < 1 || nf < 1 || nf > 2 || rootEnt < 1 || spf < 1) return null;
    if ((media & 0xF0) != 0xF0) return null;
    final total = t16 != 0 ? t16 : t32;
    if (total < 1) return null;
    final rootSectors = (rootEnt * 32 + bps - 1) ~/ bps;
    final dataSectors = total - res - nf * spf - rootSectors;
    if (dataSectors < 1) return null;
    final clusters = dataSectors ~/ spc;
    int bits;
    if (clusters < 4085) {
      bits = 12;
    } else if (clusters < 65525) {
      bits = 16;
    } else {
      return null; // FAT32 は未対応
    }
    if (start + (res + nf * spf) * bps > src.length) return null;
    final rootOffset = start + (res + nf * spf) * bps;
    final dataOffset = rootOffset + rootSectors * bps;
    final fatBytes = src.read(start + res * bps, spf * bps);
    return Fat._(src, start, bps, spc, res, nf, rootEnt, spf, total, media,
        rootSectors, clusters, bits, rootOffset, dataOffset, fatBytes);
  }

  /// 起動セクタに BPB が無いフロッピー（ゲームディスクなど）を、FAT の並びから推測して開く。
  /// 想定: 予約1セクタ・FAT2本・1セクタ/クラスタ。FAT の大きさと並びが合うものだけ採用。
  static Fat? tryGuess(ByteSource src, int start, int bps, int totalSectors) {
    if (!_secSizes.contains(bps)) return null;
    if (totalSectors < 16 || start + totalSectors * bps > src.length) return null;
    const res = 1;
    final f0 = src.read(start + res * bps, bps);
    final media = f0[0];
    if ((media & 0xF0) != 0xF0 || f0[1] != 0xFF || f0[2] != 0xFF) return null;
    for (final spc in [1, 2, 4]) {
      for (var spf = 1; spf <= 16; spf++) {
        // 2本目の FAT が1本目と同じ内容か
        if (res + 2 * spf >= totalSectors) break;
        final a = src.read(start + res * bps, spf * bps);
        final b = src.read(start + (res + spf) * bps, spf * bps);
        var same = true;
        for (var i = 0; i < a.length; i++) {
          if (a[i] != b[i]) {
            same = false;
            break;
          }
        }
        if (!same) continue;
        for (final rootEnt in [192, 224, 256, 128, 112, 64, 512]) {
          final rootSectors = (rootEnt * 32 + bps - 1) ~/ bps;
          final dataSectors = totalSectors - res - 2 * spf - rootSectors;
          if (dataSectors < spc) continue;
          final clusters = dataSectors ~/ spc;
          if (clusters >= 4085) continue;
          final need = ((clusters + 2) * 3 + 1) ~/ 2;
          if ((need + bps - 1) ~/ bps != spf) continue;
          final rootOffset = start + (res + 2 * spf) * bps;
          final fat = Fat._(src, start, bps, spc, res, 2, rootEnt, spf,
              totalSectors, media, rootSectors, clusters, 12, rootOffset,
              rootOffset + rootSectors * bps, a);
          fat.guessed = true;
          return fat;
        }
      }
    }
    return null;
  }

  int next(int c) {
    if (bits == 12) {
      final o = c + (c >> 1);
      if (o + 1 >= fat.length) return 0xFFF;
      final w = fat[o] | (fat[o + 1] << 8);
      return (c & 1) == 0 ? (w & 0xFFF) : (w >> 4);
    }
    final o = c * 2;
    if (o + 1 >= fat.length) return 0xFFFF;
    return fat[o] | (fat[o + 1] << 8);
  }

  int get _eoc => bits == 12 ? 0xFF8 : 0xFFF8;
  int get clusterBytes => spc * bps;
  int get totalBytes => clusters * clusterBytes;

  List<int> chain(int c) {
    final out = <int>[];
    final seen = <int>{};
    while (c >= 2 && c < clusters + 2 && !seen.contains(c)) {
      seen.add(c);
      out.add(c);
      c = next(c);
      if (c >= _eoc) break;
    }
    return out;
  }

  Uint8List readCluster(int c) =>
      src.read(dataOffset + (c - 2) * clusterBytes, clusterBytes);

  Uint8List readChain(int c) {
    final bb = BytesBuilder(copy: false);
    for (final x in chain(c)) {
      bb.add(readCluster(x));
    }
    return bb.takeBytes();
  }

  Uint8List readFile(DirEntry e) {
    if (e.size == 0) return Uint8List(0);
    final all = readChain(e.cluster);
    return e.size >= all.length ? all : Uint8List.sublistView(all, 0, e.size);
  }

  /// cluster == 0 でルートディレクトリ。
  List<DirEntry> list(int cluster) {
    final dirChain = cluster == 0 ? const <int>[] : chain(cluster);
    final raw = cluster == 0
        ? src.read(rootOffset, rootEntries * 32)
        : () {
            final bb = BytesBuilder(copy: false);
            for (final x in dirChain) {
              bb.add(readCluster(x));
            }
            return bb.takeBytes();
          }();
    int offOf(int o) => cluster == 0
        ? rootOffset + o
        : dataOffset + (dirChain[o ~/ clusterBytes] - 2) * clusterBytes + (o % clusterBytes);
    final out = <DirEntry>[];
    for (var o = 0; o + 32 <= raw.length; o += 32) {
      final first = raw[o];
      if (first == 0x00) break;
      if (first == 0xE5) continue;
      final attr = raw[o + 11];
      if (attr == 0x0F) continue; // LFN
      if ((attr & 0x08) != 0) {
        if (cluster == 0) {
          label = sjisDecode(raw.sublist(o, o + 11)).trimRight();
        }
        continue;
      }
      final nm = Uint8List.fromList(raw.sublist(o, o + 8));
      if (nm[0] == 0x05) nm[0] = 0xE5;
      final base = sjisDecode(nm).trimRight();
      final ext = sjisDecode(raw.sublist(o + 8, o + 11)).trimRight();
      final name = ext.isEmpty ? base : '$base.$ext';
      if (name == '.' || name == '..') continue;
      final time = _u16(raw, o + 22);
      final date = _u16(raw, o + 24);
      DateTime? dt;
      final mo = (date >> 5) & 15, d = date & 31;
      if (mo >= 1 && mo <= 12 && d >= 1) {
        dt = DateTime(1980 + (date >> 9), mo, d, math.min(time >> 11, 23),
            math.min((time >> 5) & 63, 59));
      }
      out.add(DirEntry(name, (attr & 0x10) != 0, attr, _u16(raw, o + 26),
          _u32(raw, o + 28), dt,
          entryOff: offOf(o), parent: cluster));
    }
    return out;
  }

  // ---------------------------------------------------------------- 書き込み

  int get _eocValue => bits == 12 ? 0xFFF : 0xFFFF;

  void _setNext(int c, int v) {
    if (bits == 12) {
      final o = c + (c >> 1);
      if ((c & 1) == 0) {
        fat[o] = v & 0xFF;
        fat[o + 1] = (fat[o + 1] & 0xF0) | ((v >> 8) & 0x0F);
      } else {
        fat[o] = (fat[o] & 0x0F) | ((v << 4) & 0xF0);
        fat[o + 1] = (v >> 4) & 0xFF;
      }
    } else {
      fat[c * 2] = v & 0xFF;
      fat[c * 2 + 1] = (v >> 8) & 0xFF;
    }
  }

  /// FAT を全コピー分ディスクへ書き戻す
  void _flushFat() {
    for (var i = 0; i < nfats; i++) {
      src.write(start + (reserved + i * spf) * bps, fat);
    }
  }

  void _freeChain(int c) {
    for (final x in chain(c)) {
      _setNext(x, 0);
    }
  }

  List<int> _alloc(int n) {
    final out = <int>[];
    for (var c = 2; c < clusters + 2 && out.length < n; c++) {
      if (next(c) == 0) out.add(c);
    }
    if (out.length < n) throw const FormatException('ディスクの空きが足りません');
    return out;
  }

  /// data を空きクラスタへ書いてチェーンを作り、使ったクラスタ一覧を返す
  List<int> _writeData(Uint8List data) {
    if (data.isEmpty) return const [];
    final n = (data.length + clusterBytes - 1) ~/ clusterBytes;
    final cl = _alloc(n);
    for (var i = 0; i < n; i++) {
      final chunk = Uint8List(clusterBytes);
      final from = i * clusterBytes;
      chunk.setRange(0, math.min(clusterBytes, data.length - from), data, from);
      src.write(dataOffset + (cl[i] - 2) * clusterBytes, chunk);
      _setNext(cl[i], i + 1 < n ? cl[i + 1] : _eocValue);
    }
    return cl;
  }

  /// フォルダ内の空きエントリの位置を返す。足りなければサブフォルダは1クラスタ増やす。
  int _freeSlot(int dir) {
    if (dir == 0) {
      for (var i = 0; i < rootEntries; i++) {
        final o = rootOffset + i * 32;
        final b = src.read(o, 1)[0];
        if (b == 0x00 || b == 0xE5) return o;
      }
      throw const FormatException('ルートディレクトリに空きがありません（ファイル数の上限）');
    }
    final cl = chain(dir);
    if (cl.isEmpty) throw const FormatException('フォルダが壊れています');
    for (final c in cl) {
      final base = dataOffset + (c - 2) * clusterBytes;
      final raw = src.read(base, clusterBytes);
      for (var o = 0; o < clusterBytes; o += 32) {
        if (raw[o] == 0x00 || raw[o] == 0xE5) return base + o;
      }
    }
    final nc = _alloc(1).first;
    src.write(dataOffset + (nc - 2) * clusterBytes, Uint8List(clusterBytes));
    _setNext(cl.last, nc);
    _setNext(nc, _eocValue);
    return dataOffset + (nc - 2) * clusterBytes;
  }

  /// フォルダ内の使用中エントリの (位置, 32バイト)
  List<MapEntry<int, Uint8List>> _scan(int dir) {
    final out = <MapEntry<int, Uint8List>>[];
    void eat(int base, int len) {
      final raw = src.read(base, len);
      for (var o = 0; o + 32 <= len; o += 32) {
        if (raw[o] == 0x00) return;
        if (raw[o] == 0xE5) continue;
        out.add(MapEntry(base + o, Uint8List.fromList(raw.sublist(o, o + 32))));
      }
    }

    if (dir == 0) {
      eat(rootOffset, rootEntries * 32);
    } else {
      for (final c in chain(dir)) {
        eat(dataOffset + (c - 2) * clusterBytes, clusterBytes);
      }
    }
    return out;
  }

  bool _exists(int dir, Uint8List name83, {int exceptOff = -1}) {
    for (final e in _scan(dir)) {
      if (e.key == exceptOff) continue;
      var same = true;
      for (var i = 0; i < 11; i++) {
        if (e.value[i] != name83[i]) {
          same = false;
          break;
        }
      }
      if (same) return true;
    }
    return false;
  }

  /// "name.ext" を 8.3 形式の11バイトにする。使えない名前は null。
  static Uint8List? make83(String name) {
    final n = name.trim();
    final dot = n.lastIndexOf('.');
    final base = (dot < 0 ? n : n.substring(0, dot)).toUpperCase();
    final ext = (dot < 0 ? '' : n.substring(dot + 1)).toUpperCase();
    if (base.isEmpty) return null;
    const bad = '"*+,/:;<=>?[\\]|. ';
    for (final ch in (base + ext).split('')) {
      if (bad.contains(ch) || ch.codeUnitAt(0) < 0x20) return null;
    }
    final b = sjisEncode(base);
    final x = sjisEncode(ext);
    if (b == null || x == null || b.length > 8 || x.length > 3) return null;
    final out = Uint8List(11)..fillRange(0, 11, 0x20);
    out.setRange(0, b.length, b);
    out.setRange(8, 8 + x.length, x);
    if (out[0] == 0xE5) out[0] = 0x05;
    return out;
  }

  static void _stamp(Uint8List e) {
    final n = DateTime.now();
    final y = math.min(math.max(n.year, 1980), 2107);
    final t = (n.hour << 11) | (n.minute << 5) | (n.second ~/ 2);
    final d = ((y - 1980) << 9) | (n.month << 5) | n.day;
    e[22] = t & 0xFF;
    e[23] = t >> 8;
    e[24] = d & 0xFF;
    e[25] = d >> 8;
  }

  Uint8List _mkEntry(Uint8List name83, int attr, int cluster, int size) {
    final e = Uint8List(32);
    e.setRange(0, 11, name83);
    e[11] = attr;
    _stamp(e);
    e[26] = cluster & 0xFF;
    e[27] = (cluster >> 8) & 0xFF;
    e[28] = size & 0xFF;
    e[29] = (size >> 8) & 0xFF;
    e[30] = (size >> 16) & 0xFF;
    e[31] = (size >> 24) & 0xFF;
    return e;
  }

  /// 失敗したら FAT を元に戻して例外を投げ直す
  void _tx(void Function() body) {
    final backup = Uint8List.fromList(fat);
    try {
      body();
      _flushFat();
    } catch (_) {
      fat.setAll(0, backup);
      rethrow;
    }
  }

  /// 削除（フォルダは中身ごと）
  void delete(DirEntry e) {
    if (e.entryOff < 0) throw const FormatException('位置が分からないエントリです');
    _tx(() => _delete(e));
  }

  void _delete(DirEntry e) {
    if (e.isDir) {
      for (final c in list(e.cluster)) {
        _delete(c);
      }
    }
    if (e.cluster >= 2) _freeChain(e.cluster);
    src.write(e.entryOff, Uint8List.fromList([0xE5]));
  }

  /// 名前を変える
  void rename(DirEntry e, String newName) {
    final n = make83(newName);
    if (n == null) {
      throw const FormatException('名前は 8.3 形式（本体8文字・拡張子3文字、記号の一部は不可）にしてください');
    }
    if (_exists(e.parent, n, exceptOff: e.entryOff)) {
      throw const FormatException('同じ名前がすでにあります');
    }
    src.write(e.entryOff, n);
  }

  bool _isInside(int ancestor, int d) {
    var cur = d;
    var guard = 0;
    while (cur >= 2 && guard++ < 64) {
      if (cur == ancestor) return true;
      final b = src.read(dataOffset + (cur - 2) * clusterBytes + 32, 32);
      if (b[0] != 0x2E || b[1] != 0x2E) return false;
      cur = _u16(b, 26);
    }
    return false;
  }

  /// 別のフォルダへ移す（中身は動かさず、エントリだけ移す）
  void move(DirEntry e, int destDir) {
    if (destDir == e.parent) return;
    if (e.isDir && _isInside(e.cluster, destDir)) {
      throw const FormatException('フォルダを自分自身の中には移せません');
    }
    final raw = src.read(e.entryOff, 32);
    if (_exists(destDir, Uint8List.sublistView(raw, 0, 11))) {
      throw FormatException('移動先に同じ名前があります: ${e.name}');
    }
    _tx(() {
      final slot = _freeSlot(destDir);
      src.write(slot, raw);
      src.write(e.entryOff, Uint8List.fromList([0xE5]));
      if (e.isDir && e.cluster >= 2) {
        final dd = dataOffset + (e.cluster - 2) * clusterBytes + 32;
        final b = src.read(dd, 32);
        if (b[0] == 0x2E && b[1] == 0x2E) {
          src.write(dd + 26, Uint8List.fromList([destDir & 0xFF, (destDir >> 8) & 0xFF]));
        }
      }
    });
  }

  /// ファイルの中身を丸ごと置き換える（編集の保存）
  void replaceFile(DirEntry e, Uint8List data) {
    _tx(() {
      if (e.cluster >= 2) _freeChain(e.cluster);
      final cl = _writeData(data);
      final raw = src.read(e.entryOff, 32);
      final first = cl.isEmpty ? 0 : cl.first;
      raw[26] = first & 0xFF;
      raw[27] = (first >> 8) & 0xFF;
      raw[28] = data.length & 0xFF;
      raw[29] = (data.length >> 8) & 0xFF;
      raw[30] = (data.length >> 16) & 0xFF;
      raw[31] = (data.length >> 24) & 0xFF;
      _stamp(raw);
      src.write(e.entryOff, raw);
    });
  }

  /// フォルダ dir にファイルを追加
  void addFile(int dir, String name, Uint8List data) {
    final n = make83(name);
    if (n == null) {
      throw FormatException('「$name」は 8.3 形式の名前にできません。名前を変えてください');
    }
    if (_exists(dir, n)) throw FormatException('同じ名前がすでにあります: $name');
    _tx(() {
      final slot = _freeSlot(dir);
      final cl = _writeData(data);
      src.write(slot, _mkEntry(n, 0x20, cl.isEmpty ? 0 : cl.first, data.length));
    });
  }

  /// フォルダ dir に新しいフォルダを作る
  void mkdir(int dir, String name) {
    final n = make83(name);
    if (n == null) throw const FormatException('フォルダ名は 8.3 形式にしてください');
    if (_exists(dir, n)) throw const FormatException('同じ名前がすでにあります');
    _tx(() {
      final slot = _freeSlot(dir);
      final c = _alloc(1).first;
      final buf = Uint8List(clusterBytes);
      final dot = Uint8List(11)..fillRange(0, 11, 0x20);
      dot[0] = 0x2E;
      final dd = Uint8List(11)..fillRange(0, 11, 0x20);
      dd[0] = 0x2E;
      dd[1] = 0x2E;
      buf.setRange(0, 32, _mkEntry(dot, 0x10, c, 0));
      buf.setRange(32, 64, _mkEntry(dd, 0x10, dir, 0));
      src.write(dataOffset + (c - 2) * clusterBytes, buf);
      _setNext(c, _eocValue);
      src.write(slot, _mkEntry(n, 0x10, c, 0));
    });
  }

  // ------------------------------------------------------------ システム転送

  /// 連続した空きクラスタ n 個の先頭を返す（IO.SYS などは連続している必要がある）
  int _allocRun(int n) {
    var run = 0;
    for (var c = 2; c < clusters + 2; c++) {
      if (next(c) == 0) {
        run++;
        if (run == n) return c - n + 1;
      } else {
        run = 0;
      }
    }
    throw const FormatException('連続した空きが足りません（先に不要なファイルを消してください）');
  }

  /// クラスタ列 cl を FAT の上でつなぐ（中身はまだ書かない）
  void _link(List<int> cl) {
    for (var i = 0; i < cl.length; i++) {
      _setNext(cl[i], i + 1 < cl.length ? cl[i + 1] : _eocValue);
    }
  }

  void _fill(List<int> cl, Uint8List data) {
    for (var i = 0; i < cl.length; i++) {
      final chunk = Uint8List(clusterBytes);
      final from = i * clusterBytes;
      chunk.setRange(0, math.min(clusterBytes, data.length - from), data, from);
      src.write(dataOffset + (cl[i] - 2) * clusterBytes, chunk);
    }
  }

  static const List<String> systemNames = ['IO.SYS', 'MSDOS.SYS', 'COMMAND.COM'];

  /// 使用中のクラスタ → 持ち主（どのエントリの、前のクラスタはどれか）
  Map<int, _Own> _owners() {
    final map = <int, _Own>{};
    final seenDirs = <int>{};
    void walk(int dir, int depth) {
      if (depth > 40) return;
      for (final e in list(dir)) {
        if (e.cluster < 2) continue;
        final ch = chain(e.cluster);
        for (var i = 0; i < ch.length; i++) {
          map[ch[i]] = _Own(i == 0 ? -1 : ch[i - 1], e);
        }
        if (e.isDir && seenDirs.add(e.cluster)) walk(e.cluster, depth + 1);
      }
    }

    walk(0, 0);
    return map;
  }

  static Uint8List _w16(int v) => Uint8List.fromList([v & 0xFF, (v >> 8) & 0xFF]);

  /// クラスタ c の中身を空きクラスタ f へ移し、持ち主の指す先も直す
  void _moveCluster(int c, int f, _Own own) {
    src.write(dataOffset + (f - 2) * clusterBytes, readCluster(c));
    _setNext(f, next(c));
    if (own.prev >= 0) {
      _setNext(own.prev, f);
    } else {
      src.write(own.entry.entryOff + 26, _w16(f));
    }
    _setNext(c, 0);
    if (own.prev < 0 && own.entry.isDir) {
      // フォルダの先頭が動いたので、自分の「.」と、中のフォルダの「..」を直す
      final base = dataOffset + (f - 2) * clusterBytes;
      if (src.read(base, 1)[0] == 0x2E) src.write(base + 26, _w16(f));
      for (final k in list(f)) {
        if (!k.isDir || k.cluster < 2) continue;
        final kb = dataOffset + (k.cluster - 2) * clusterBytes + 32;
        final dd = src.read(kb, 2);
        if (dd[0] == 0x2E && dd[1] == 0x2E) src.write(kb + 26, _w16(f));
      }
    }
  }

  /// [from]（システムの入ったディスク）の起動セクタとシステムファイルを、このディスクへ移す。
  /// IO.SYS・MSDOS.SYS は、ルートの先頭2つ・データ領域の先頭から続けて置く
  /// （先頭にあったファイルは、空きへ引っ越す）。戻り値は、移したものの説明。
  String installSystem(Fat from) {
    if (guessed) {
      throw const FormatException('このディスクは起動セクタに BPB が無いため、システムは移せません');
    }
    if (from.bps != bps) throw const FormatException('セクタの大きさが違うディスクには移せません');
    final names = [for (final n in systemNames) make83(n)!];
    final srcEnt = <DirEntry>[];
    final data = <Uint8List>[];
    for (final n in systemNames) {
      DirEntry? hit;
      for (final e in from.list(0)) {
        if (!e.isDir && e.name.toUpperCase() == n) {
          hit = e;
          break;
        }
      }
      if (hit == null) throw FormatException('元のディスクに $n がありません');
      srcEnt.add(hit);
      data.add(from.readFile(hit));
    }
    // 起動セクタ: 元のコードに、このディスクの BPB（ジャンプ先まで）を残して差し替える
    final sb = from.src.read(from.start, from.bps);
    final tb = src.read(start, bps);
    int end;
    if (sb[0] == 0xEB) {
      end = 2 + sb[1];
    } else if (sb[0] == 0xE9) {
      end = 3 + _u16(sb, 1);
    } else {
      throw const FormatException('元の起動セクタの形式が想定外です（先頭が JMP ではありません）');
    }
    if (end < 0x24 || end > bps) throw const FormatException('元の起動セクタの形式が想定外です');
    final boot = Uint8List.fromList(sb);
    boot.setRange(0x0B, end, tb.sublist(0x0B, end));

    // ルートの状態を調べる
    final root = src.read(rootOffset, rootEntries * 32);
    bool isFree(int i) => root[i * 32] == 0x00 || root[i * 32] == 0xE5;
    bool isOldSys(int i) {
      if (isFree(i)) return false;
      for (final n in names) {
        var same = true;
        for (var k = 0; k < 11; k++) {
          if (root[i * 32 + k] != n[k]) {
            same = false;
            break;
          }
        }
        if (same) return true;
      }
      return false;
    }

    final oldOffs = <int>[];
    final oldSet = <int>{};
    final oldHeads = <int>[];
    for (var i = 0; i < rootEntries; i++) {
      if (!isOldSys(i)) continue;
      oldOffs.add(rootOffset + i * 32);
      final c = _u16(root, i * 32 + 26);
      if (c >= 2) {
        oldHeads.add(c);
        oldSet.addAll(chain(c));
      }
    }
    var otherIn01 = 0;
    for (var i = 0; i < 2 && i < rootEntries; i++) {
      if (!isFree(i) && !isOldSys(i)) otherIn01++;
    }
    var avail = 0;
    for (var i = 2; i < rootEntries; i++) {
      if (isFree(i) || isOldSys(i)) avail++;
    }
    if (rootEntries < 3 || avail < otherIn01 + 1) {
      throw const FormatException('ルートディレクトリに空きがありません（ファイル数の上限）');
    }

    int count(Uint8List d) => (d.length + clusterBytes - 1) ~/ clusterBytes;
    final nIO = count(data[0]), nMS = count(data[1]), nCmd = count(data[2]);
    final rEnd = 2 + nIO + nMS; // データ領域の先頭 [2, rEnd) をシステムに使う
    if (rEnd > clusters + 2) throw const FormatException('ディスクが小さくて、システムが入りません');
    // 空きの見込み: 先頭の領域に居座っているものの引っ越し先と COMMAND.COM の分が、外側に要る
    var blockers = 0;
    for (var c = 2; c < rEnd; c++) {
      if (next(c) != 0 && !oldSet.contains(c)) blockers++;
    }
    var outsideFree = 0;
    for (var c = rEnd; c < clusters + 2; c++) {
      if (next(c) == 0 || oldSet.contains(c)) outsideFree++;
    }
    if (outsideFree < blockers + nCmd) {
      throw const FormatException('ディスクの空きが足りません（システムと、引っ越すファイルの分が要ります）');
    }
    final bad = bits == 12 ? 0xFF7 : 0xFFF7;

    try {
      // --- 古いシステムを消す
      for (final o in oldOffs) {
        src.write(o, Uint8List.fromList([0xE5]));
      }
      for (final c in oldHeads) {
        _freeChain(c);
      }
      // --- 先頭の領域を空ける（居座っているものを、後ろの空きへ引っ越す）
      for (var guard = 0; guard < rEnd + 8; guard++) {
        int hit = -1;
        for (var c = 2; c < rEnd; c++) {
          if (next(c) != 0) {
            hit = c;
            break;
          }
        }
        if (hit < 0) break;
        if (next(hit) == bad) throw const FormatException('先頭の領域に不良クラスタがあります');
        final own = _owners()[hit];
        if (own == null) throw const FormatException('先頭の領域に、持ち主の分からないデータがあり移せません');
        var f = -1;
        for (var x = rEnd; x < clusters + 2; x++) {
          if (next(x) == 0) {
            f = x;
            break;
          }
        }
        if (f < 0) throw const FormatException('ディスクの空きが足りません');
        _moveCluster(hit, f, own);
      }
      for (var c = 2; c < rEnd; c++) {
        if (next(c) != 0) throw const FormatException('先頭の領域を空けられませんでした');
      }
      // --- 置く場所を FAT につなぐ
      final ioCl = <int>[for (var k = 0; k < nIO; k++) 2 + k];
      final msCl = <int>[for (var k = 0; k < nMS; k++) 2 + nIO + k];
      _link(ioCl);
      _link(msCl);
      final cmdCl = nCmd == 0 ? <int>[] : _alloc(nCmd);
      _link(cmdCl);
      // --- ルートの先頭2つを空ける（居たファイルは後ろへ）
      for (var i = 0; i < 2; i++) {
        final o = rootOffset + i * 32;
        final b = src.read(o, 1)[0];
        if (b == 0x00 || b == 0xE5) continue;
        var j = 2;
        for (; j < rootEntries; j++) {
          final bj = src.read(rootOffset + j * 32, 1)[0];
          if (bj == 0x00 || bj == 0xE5) break;
        }
        if (j >= rootEntries) throw const FormatException('ルートディレクトリに空きがありません');
        src.write(rootOffset + j * 32, src.read(o, 32));
        src.write(o, Uint8List.fromList([0xE5]));
      }
      // --- 書く
      _fill(ioCl, data[0]);
      _fill(msCl, data[1]);
      _fill(cmdCl, data[2]);
      src.write(rootOffset, _mkEntry(names[0], srcEnt[0].attr, ioCl.first, data[0].length));
      src.write(rootOffset + 32, _mkEntry(names[1], srcEnt[1].attr, msCl.first, data[1].length));
      src.write(_freeSlot(0),
          _mkEntry(names[2], srcEnt[2].attr, cmdCl.isEmpty ? 0 : cmdCl.first, data[2].length));
      src.write(start, boot);
      _flushFat();
    } catch (_) {
      // 途中でも、ディスクの中身と FAT がちぐはぐにならないようにそろえておく
      _flushFat();
      rethrow;
    }
    return 'IO.SYS ${data[0].length} B / MSDOS.SYS ${data[1].length} B / COMMAND.COM ${data[2].length} B と、起動セクタ'
        '（IO.SYS はデータ領域の先頭 クラスタ2 から）';
  }

  int freeClusters() {
    var n = 0;
    for (var c = 2; c < clusters + 2; c++) {
      if (next(c) == 0) n++;
    }
    return n;
  }
}

class Volume {
  final String name;
  final Fat fat;
  Volume(this.name, this.fat);
}

List<Volume> findVolumes(Disk disk) {
  final out = <Volume>[];
  final ss = disk.sectorSize;
  if (disk.isHdd && disk.sectors > 0) {
    // PC-98 のパーティション表は 2番目のセクタ (LBA 1)
    final t = disk.src.read(ss, ss);
    final n = math.min(16, ss ~/ 32);
    for (var i = 0; i < n; i++) {
      final e = Uint8List.sublistView(t, i * 32, i * 32 + 32);
      if (e[1] == 0) continue;
      final sec = e[8], head = e[9], cyl = _u16(e, 10);
      final lba = (cyl * disk.heads + head) * disk.sectors + sec;
      final fat = Fat.tryParse(disk.src, lba * ss);
      if (fat != null) {
        var name = sjisDecode(e.sublist(16, 32)).replaceAll(RegExp(r'[\u0000 ]+$'), '');
        if (name.isEmpty) name = 'パーティション${out.length + 1}';
        out.add(Volume(name, fat));
      }
    }
    if (out.isEmpty) {
      for (final off in [0, disk.heads * disk.sectors * ss]) {
        final fat = Fat.tryParse(disk.src, off);
        if (fat != null) out.add(Volume('ボリューム', fat));
      }
    }
    return out;
  }
  var fat = Fat.tryParse(disk.src, 0);
  fat ??= Fat.tryGuess(disk.src, 0, ss, disk.src.length ~/ ss);
  if (fat != null) out.add(Volume('ボリューム', fat));
  return out;
}
