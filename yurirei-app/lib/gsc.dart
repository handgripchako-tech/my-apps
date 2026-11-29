// ライアーソフト（codeX RScript）の台本 .gsc を読む。
// ヘッダ u32×9: [全体, ヘッダ長, 命令長, 文字列索引長, 文字列データ長, ...]
// 命令は u16。0x1000 以上は式（0xFxxx は u16×2、他は u16×3）、それ未満は表の個数だけ i32。
import 'dart:typed_data';

import 'sjis.dart';

const Map<int, int> _argCount = {
  0x03: 1, 0x05: 1, 0x0D: 1, 0x0C: 2, 0x14: 2, 0x1A: 0, 0x1C: 3, 0x1E: 6,
  0x51: 7, 0x52: 6, 0x53: 1, 0x79: 2, 0xC8: 11, 0xFF: 5,
  0x04: 1, 0x08: 0, 0x0A: 0, 0x0B: 0, 0x0F: 12, 0x10: 1, 0x11: 0, 0x12: 2,
  0x13: 1, 0x15: 1, 0x16: 4, 0x17: 4, 0x18: 2, 0x19: 2, 0x1B: 0, 0x1D: 2,
  0x20: 6, 0x21: 5, 0x22: 5, 0x23: 2, 0x24: 2, 0x25: 2, 0x26: 3, 0x27: 3,
  0x28: 2, 0x29: 2, 0x2A: 2, 0x2B: 2, 0x2C: 1, 0x2D: 2, 0x2E: 1, 0x2F: 2,
  0x30: 2, 0x31: 2, 0x32: 0, 0x33: 0, 0x34: 0, 0x35: 1, 0x37: 0, 0x38: 5,
  0x39: 0, 0x3A: 0, 0x3B: 4, 0x3C: 3, 0x3D: 2, 0x3E: 1, 0x3F: 3, 0x40: 1,
  0x41: 1, 0x42: 4, 0x43: 1, 0x44: 0, 0x45: 0, 0x46: 4, 0x47: 4, 0x48: 1,
  0x49: 3, 0x4A: 1, 0x4B: 5, 0x4D: 4, 0x50: 1, 0x5A: 3, 0x5B: 5, 0x5C: 2,
  0x5D: 2, 0x5E: 1, 0x5F: 2, 0x60: 2, 0x61: 2, 0x62: 2, 0x63: 3, 0x64: 3,
  0x65: 2, 0x66: 1, 0x67: 2, 0x68: 4, 0x69: 1, 0x6A: 5, 0x6B: 3, 0x6C: 3,
  0x6E: 3, 0x6F: 3, 0x70: 1, 0x71: 2, 0x72: 2, 0x73: 2, 0x74: 2, 0x75: 2,
  0x78: 2, 0x82: 4, 0x83: 5, 0x84: 2, 0x86: 3, 0x87: 5, 0x88: 3, 0x96: 2,
  0x97: 2, 0x98: 2, 0x99: 2, 0x9A: 2, 0x9B: 2, 0x9E: 2, 0x9F: 2, 0x9C: 3,
  0x9D: 5, 0xC9: 5, 0xCA: 3, 0xD2: 2, 0xD3: 4, 0xD4: 1, 0xD5: 3, 0xDC: 3,
  0xDD: 2, 0xDE: 0, 0xDF: 2, 0xE1: 5, 0xE6: 1, 0xE7: 1,
};

class Instr {
  final int pos;
  final int op;
  final List<int> a;
  const Instr(this.pos, this.op, this.a);
}

class Gsc {
  final String name;
  final List<Instr> code;
  final List<String> strings;
  final Map<int, int> index; // バイト位置 → 命令番号

  Gsc._(this.name, this.code, this.strings, this.index);

  int get messageCount => code.where((i) => i.op == 0x51).length;

  String str(int i) => (i >= 0 && i < strings.length) ? strings[i] : '';

  factory Gsc.parse(String name, Uint8List d) {
    final bd = ByteData.sublistView(d);
    final hs = bd.getUint32(4, Endian.little);
    final cs = bd.getUint32(8, Endian.little);
    final ix = bd.getUint32(12, Endian.little);
    final so = hs + cs;
    final base = so + ix;
    final strings = <String>[];
    for (var k = 0; k < ix ~/ 4; k++) {
      var p = base + bd.getUint32(so + k * 4, Endian.little);
      final start = p;
      while (p < d.length && d[p] != 0) {
        p++;
      }
      strings.add(sjisDecode(d.sublist(start, p)));
    }
    final code = <Instr>[];
    final index = <int, int>{};
    var p = hs;
    final end = hs + cs;
    while (p + 2 <= end) {
      final pos = p - hs;
      final op = bd.getUint16(p, Endian.little);
      p += 2;
      final a = <int>[];
      if (op >= 0x1000) {
        final k = (op & 0xF000) == 0xF000 ? 2 : 3;
        for (var i = 0; i < k; i++) {
          a.add(bd.getInt16(p, Endian.little));
          p += 2;
        }
      } else if (op == 0x0E) {
        a.add(bd.getInt16(p, Endian.little));
        p += 2;
        for (var i = 0; i < 14; i++) {
          a.add(bd.getInt32(p, Endian.little));
          p += 4;
        }
      } else if (op == 0x09) {
        a.add(bd.getInt16(p, Endian.little));
        p += 2;
      } else {
        final n = _argCount[op] ?? 0;
        for (var i = 0; i < n; i++) {
          a.add(bd.getInt32(p, Endian.little));
          p += 4;
        }
      }
      index[pos] = code.length;
      code.add(Instr(pos, op, a));
    }
    return Gsc._(name, code, strings, index);
  }
}

/// 台詞の文字列を表示用に整える（<01> などの制御を消し、|漢字[よみ] をルビ風に）
String cleanText(String s) {
  s = s.replaceAll(RegExp(r'<[0-9A-Fa-f]{2}>'), '');
  // ^n = 改行、^cN = 文字色（色はまだ使わないので消す）
  s = s.replaceAll(RegExp(r'\^c[0-9]'), '').replaceAll('^n', '\n');
  s = s.replaceAllMapped(RegExp(r'\|([^\[\|]+)\[([^\]]+)\]'), (m) => '${m[1]}（${m[2]}）');
  return s;
}
