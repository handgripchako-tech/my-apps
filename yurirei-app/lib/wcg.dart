// ライアーソフトの .wcg 画像の解読。
// GARbro の ImageWCG.cs（MIT License, Copyright (C) 2014-2016 by morkt）を Dart に移植したもの。
// ヘッダ "WG" / 幅u32@8 / 高さu32@12。0x10 から2ブロック（上位16bit=R,A → 下位16bit=B,G）。
// 出力は RGBA（αは格納時に反転されているので戻す）。
import 'dart:typed_data';

class WcgImage {
  final int width;
  final int height;
  final Uint8List rgba;
  const WcgImage(this.width, this.height, this.rgba);
}

WcgImage decodeWcg(Uint8List d) {
  if (d.length < 16 || d[0] != 0x57 || d[1] != 0x47) {
    throw const FormatException('wcgではありません');
  }
  final bd = ByteData.sublistView(d);
  final w = bd.getUint32(8, Endian.little);
  final h = bd.getUint32(12, Endian.little);
  final px = w * h;
  final out = Uint8List(px * 4);
  final r = _unpack(d, bd, 16, d.length - 16, out, 2, px);
  if (r != null) {
    _unpack(d, bd, r[0], r[1], out, 0, px);
  }
  for (var o = 0; o < out.length; o += 4) {
    final b = out[o];
    out[o] = out[o + 2];
    out[o + 2] = b;
    final al = 255 - out[o + 3];
    out[o + 3] = al;
    // Flutter の decodeImageFromPixels は「α掛け済み」として扱うので、ここで掛けておく
    // （透明部分に白い色が残っている立ち絵が、白い四角になって見えるのを防ぐ）
    if (al == 0) {
      out[o] = 0;
      out[o + 1] = 0;
      out[o + 2] = 0;
    } else if (al < 255) {
      out[o] = (out[o] * al + 127) ~/ 255;
      out[o + 1] = (out[o + 1] * al + 127) ~/ 255;
      out[o + 2] = (out[o + 2] * al + 127) ~/ 255;
    }
  }
  return WcgImage(w, h, out);
}

class _Bits {
  final Uint8List d;
  int p;
  int buf = 0;
  int n = 0;
  _Bits(this.d, this.p);

  int get(int count) {
    while (n < count) {
      buf = (buf << 8) | (p < d.length ? d[p] : 0);
      p++;
      n += 8;
    }
    n -= count;
    final v = (buf >> n) & ((1 << count) - 1);
    buf &= (1 << n) - 1;
    return v;
  }
}

List<int>? _unpack(Uint8List d, ByteData bd, int src, int srcSize,
    Uint8List out, int offset, int pixels) {
  if (srcSize < 12) throw const FormatException('wcg: サイズ不足');
  srcSize -= 12;
  final unpacked = bd.getUint32(src, Endian.little);
  final dataSize = bd.getUint32(src + 4, Endian.little);
  final indexSize = bd.getUint16(src + 8, Endian.little);
  if (unpacked != pixels * 2) throw const FormatException('wcg: 画像サイズが合わない');
  if (indexSize == 0 || indexSize * 2 > srcSize) {
    throw const FormatException('wcg: 索引サイズがおかしい');
  }
  srcSize -= indexSize * 2;
  if (dataSize > srcSize) throw const FormatException('wcg: データサイズがおかしい');
  final index = Uint16List(indexSize);
  for (var i = 0; i < indexSize; i++) {
    index[i] = bd.getUint16(src + 12 + i * 2, Endian.little);
  }
  final dataPos = src + 12 + indexSize * 2;
  final bits = _Bits(d, dataPos);
  final small = indexSize < 0x1002;
  final limit = small ? 6 : 14;
  final ibl = small ? 3 : 4;
  var left = pixels;
  var edi = offset;
  while (left > 0) {
    var cnt = 1;
    var ln = bits.get(ibl);
    if (ln == 0) {
      cnt = bits.get(4) + 2;
      ln = bits.get(ibl);
    }
    if (ln == 0) return null;
    ln -= 1;
    int idx;
    if (ln == 0) {
      idx = bits.get(1);
    } else if (ln < limit) {
      idx = (1 << ln) | bits.get(ln);
    } else {
      while (bits.get(1) != 0) {
        if (ln >= 0x10) throw const FormatException('wcg: 索引の長さがおかしい');
        ln++;
      }
      idx = (1 << ln) | bits.get(ln);
    }
    if (idx >= indexSize || cnt > left) return null;
    left -= cnt;
    final word = index[idx];
    final lo = word & 0xFF;
    final hi = word >> 8;
    for (var k = 0; k < cnt; k++) {
      out[edi] = lo;
      out[edi + 1] = hi;
      edi += 4;
    }
  }
  return [dataPos + dataSize, srcSize - dataSize];
}
