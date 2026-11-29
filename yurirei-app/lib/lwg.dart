// ライアーソフトの .lwg（複数の wcg を位置付きで1つに束ねたもの）。grps.xfl の savescrn.lwg など。
// 形式: "LG" / 高さu32@4 / 幅u32@8 / 件数i32@12 / 索引サイズu32@20 /
//   索引@0x18: [x i32, y i32, 1バイト, 位置u32, サイズu32, 名前長u8, 名前]×件数 / データは 0x18+索引サイズ+4 起点
import 'dart:typed_data';

class LwgLayer {
  final String name;
  final int x, y, offset, size;
  const LwgLayer(this.name, this.x, this.y, this.offset, this.size);
}

List<LwgLayer> lwgLayers(Uint8List d) {
  if (d.length < 0x18 || d[0] != 0x4C || d[1] != 0x47) return const [];
  final b = ByteData.sublistView(d);
  final count = b.getInt32(12, Endian.little);
  final isz = b.getUint32(20, Endian.little);
  final base = 0x18 + isz + 4;
  var p = 0x18;
  final out = <LwgLayer>[];
  for (var i = 0; i < count && p + 18 <= d.length; i++) {
    final x = b.getInt32(p, Endian.little);
    final y = b.getInt32(p + 4, Endian.little);
    final off = b.getUint32(p + 9, Endian.little);
    final sz = b.getUint32(p + 13, Endian.little);
    final nl = d[p + 17];
    final name = String.fromCharCodes(d.sublist(p + 18, p + 18 + nl));
    out.add(LwgLayer(name, x, y, base + off, sz));
    p += 18 + nl;
  }
  return out;
}

/// 層の wcg のバイト列（見つからなければ null）
Uint8List? lwgLayerBytes(Uint8List d, String layer) {
  for (final l in lwgLayers(d)) {
    if (l.name == layer && l.offset + l.size <= d.length) {
      return Uint8List.sublistView(d, l.offset, l.offset + l.size);
    }
  }
  return null;
}
