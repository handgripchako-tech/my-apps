// ライアーソフトの .xfl アーカイブ（"LB\x01\x00"）を読む。
// 形式: 署名4 / 索引サイズu32 / 件数u32 / [名前32(cp932), 位置u32, サイズu32]×件数 / データ
// 位置は 12+索引サイズ 起点。voice.xfl のように中に .xfl が入れ子になることがある。
import 'dart:io';
import 'dart:typed_data';

import 'sjis.dart';

class XflEntry {
  final int offset;
  final int size;
  const XflEntry(this.offset, this.size);
}

class Xfl {
  final RandomAccessFile _raf;
  final Map<String, XflEntry> entries;
  final Map<String, Xfl> _subs = {};

  Xfl._(this._raf, this.entries);

  static Xfl open(String path) {
    final raf = File(path).openSync();
    return Xfl._(raf, _readIndex(raf, 0));
  }

  static Map<String, XflEntry> _readIndex(RandomAccessFile raf, int base) {
    raf.setPositionSync(base);
    final head = raf.readSync(12);
    if (head.length < 12 || head[0] != 0x4C || head[1] != 0x42) {
      throw const FormatException('xflではありません');
    }
    final hb = ByteData.sublistView(head);
    final indexSize = hb.getUint32(4, Endian.little);
    final count = hb.getUint32(8, Endian.little);
    final idx = raf.readSync(indexSize);
    final ib = ByteData.sublistView(idx);
    final dataBase = base + 12 + indexSize;
    final map = <String, XflEntry>{};
    for (var i = 0; i < count && (i + 1) * 0x28 <= idx.length; i++) {
      final o = i * 0x28;
      var end = o;
      while (end < o + 32 && idx[end] != 0) {
        end++;
      }
      final name = sjisDecode(idx.sublist(o, end)).toLowerCase();
      map[name] = XflEntry(dataBase + ib.getUint32(o + 32, Endian.little),
          ib.getUint32(o + 36, Endian.little));
    }
    return map;
  }

  bool has(String name) => entries.containsKey(name.toLowerCase());

  Uint8List? read(String name) {
    final e = entries[name.toLowerCase()];
    if (e == null) return null;
    _raf.setPositionSync(e.offset);
    return _raf.readSync(e.size);
  }

  /// 入れ子の xfl（例: voice.xfl の中の "1.xfl"）
  Xfl? sub(String name) {
    final key = name.toLowerCase();
    final cached = _subs[key];
    if (cached != null) return cached;
    final e = entries[key];
    if (e == null) return null;
    try {
      final x = Xfl._(_raf, _readIndex(_raf, e.offset));
      _subs[key] = x;
      return x;
    } catch (_) {
      return null;
    }
  }
}
