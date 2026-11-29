// 場面切り替えのワイプ用マスク（grps.xfl の efNN.msk）。中身は 800×600 の BMP（24bit か 8bit パレット）。
// 濃さ（0〜255）の低いところから順に新しい絵が出てくる。
import 'dart:typed_data';

class MaskPixels {
  final int width, height;
  final Uint8List rgba;
  const MaskPixels(this.width, this.height, this.rgba);
}

MaskPixels? decodeMask(Uint8List d) {
  if (d.length < 54 || d[0] != 0x42 || d[1] != 0x4D) return null;
  final b = ByteData.sublistView(d);
  final off = b.getUint32(10, Endian.little);
  final w = b.getInt32(18, Endian.little);
  var h = b.getInt32(22, Endian.little);
  final bpp = b.getUint16(28, Endian.little);
  final topDown = h < 0;
  if (topDown) h = -h;
  if (w <= 0 || h <= 0 || (bpp != 8 && bpp != 24)) return null;
  final hdr = b.getUint32(14, Endian.little);
  final pal = 14 + hdr;
  final stride = ((w * bpp + 31) ~/ 32) * 4;
  final out = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    final src = off + (topDown ? y : h - 1 - y) * stride;
    if (src + w * (bpp ~/ 8) > d.length) break;
    for (var x = 0; x < w; x++) {
      int v;
      if (bpp == 8) {
        final idx = d[src + x];
        final p = pal + idx * 4;
        v = p + 2 < d.length ? d[p + 2] : idx; // パレットの赤（灰色なので同じ）
      } else {
        v = d[src + x * 3 + 2];
      }
      final o = (y * w + x) * 4;
      out[o] = v;
      out[o + 1] = v;
      out[o + 2] = v;
      out[o + 3] = 255;
    }
  }
  return MaskPixels(w, h, out);
}
