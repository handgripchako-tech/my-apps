// ウディタの .wolf（DxLib DXアーカイブ Ver8、暗号 v2.225〜v3.14）を、展開せずに直接読む。
// 参考: UberWolf / DxLib DXArchive（MIT）。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'sjis.dart';

const _keys = <int, List<int>>{
  0x12C: [0x0F, 0x53, 0xE1, 0x3E, 0x8E, 0xB5, 0x41, 0x91, 0x52, 0x16, 0x55, 0xAE, 0x34, 0xC9, 0x8F, 0x79, 0x59, 0x2F, 0x59, 0x6B, 0x95, 0x19, 0x9B, 0x1B, 0x35, 0x9A, 0x2F, 0xDE, 0xC9, 0x7C, 0x12, 0x96, 0xC3, 0x14, 0xB5, 0x0F, 0x53, 0xE1, 0x3E, 0x8E],
  0x13A: [0x31, 0xF9, 0x01, 0x36, 0xA3, 0xE3, 0x8D, 0x3C, 0x7B, 0xC3, 0x7D, 0x25, 0xAD, 0x63, 0x28, 0x19, 0x1B, 0xF7, 0x8E, 0x6C, 0xC4, 0xE5, 0xE2, 0x76, 0x82, 0xEA, 0x4F, 0xED, 0x61, 0xDA, 0xE0, 0x44, 0x5B, 0xB6, 0x46, 0x3B, 0x06, 0xD5, 0xCE, 0xB6, 0x78, 0x58, 0xD0, 0x7C, 0x82],
};
// v2.225（暗号バージョン 0）
const _key225 = 'WLFRPrO!p(;s5((8P@((UFWlu\$#5(=';
const _none64 = -1; // 0xFFFFFFFFFFFFFFFF を符号付きで読むと -1

final List<int> _crcTable = () {
  final t = List<int>.filled(256, 0);
  for (var i = 0; i < 256; i++) {
    var c = i;
    for (var j = 0; j < 8; j++) {
      c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1);
    }
    t[i] = c;
  }
  return t;
}();

int _crc32(List<int> d) {
  var c = 0xFFFFFFFF;
  for (final b in d) {
    c = _crcTable[(c ^ b) & 0xFF] ^ (c >> 8);
  }
  return c ^ 0xFFFFFFFF;
}

Uint8List _keyCreate(List<int> src) {
  if (src.length < 4) src = [...src, ...ascii.encode('DXARC')];
  final ev = <int>[], od = <int>[];
  for (var i = 0; i < src.length; i++) {
    (i.isEven ? ev : od).add(src[i]);
  }
  final a = _crc32(ev), b = _crc32(od);
  return Uint8List.fromList([a & 255, a >> 8 & 255, a >> 16 & 255, a >> 24 & 255, b & 255, b >> 8 & 255, b >> 16 & 255]);
}

void _keyConv(Uint8List d, int pos, Uint8List? key) {
  if (key == null) return;
  var j = pos % 7;
  for (var i = 0; i < d.length; i++) {
    d[i] ^= key[j];
    if (++j == 7) j = 0;
  }
}

Uint8List huffmanDecode(Uint8List src) {
  var bp = 0;
  int rd(int n) {
    var r = 0;
    for (var i = 0; i < n; i++) {
      final bit = (src[bp >> 3] >> (7 - (bp & 7))) & 1;
      r |= bit << (n - 1 - i);
      bp++;
    }
    return r;
  }

  final orig = rd(rd(6) + 1);
  rd(rd(6) + 1);
  final weight = List<int>.filled(511, 0);
  for (var i = 0; i < 256; i++) {
    final bn = (rd(3) + 1) * 2;
    final minus = rd(1);
    final sv = rd(bn);
    weight[i] = i == 0 ? sv : ((minus == 1 ? weight[i - 1] - sv : weight[i - 1] + sv) & 0xFFFF);
  }
  final head = (bp + 7) >> 3;
  final parent = List<int>.filled(511, -1);
  final c0 = List<int>.filled(511, -1), c1 = List<int>.filled(511, -1);
  var nodeNum = 256, dataNum = 256;
  while (dataNum > 1) {
    var m1 = -1, m2 = -1, idx = 0, cnt = 0;
    while (cnt < dataNum) {
      if (parent[idx] == -1) {
        cnt++;
        if (m1 == -1 || weight[m1] > weight[idx]) {
          m2 = m1;
          m1 = idx;
        } else if (m2 == -1 || weight[m2] > weight[idx]) {
          m2 = idx;
        }
      }
      idx++;
    }
    weight[nodeNum] = weight[m1] + weight[m2];
    c0[nodeNum] = m1;
    c1[nodeNum] = m2;
    parent[m1] = nodeNum;
    parent[m2] = nodeNum;
    nodeNum++;
    dataNum--;
  }
  final root = nodeNum - 1;
  final out = Uint8List(orig);
  var p = head * 8;
  for (var o = 0; o < orig; o++) {
    var n = root;
    while (n > 255) {
      final bit = (src[p >> 3] >> (p & 7)) & 1;
      p++;
      n = bit == 0 ? c0[n] : c1[n];
    }
    out[o] = n;
  }
  return out;
}

Uint8List lzDecode(Uint8List src) {
  final bd = ByteData.sublistView(src);
  final destSize = bd.getUint32(0, Endian.little);
  final srcSize = bd.getUint32(4, Endian.little) - 9;
  final kc = src[8];
  final out = Uint8List(destSize);
  var sp = 9, dp = 0;
  final end = 9 + srcSize;
  while (sp < end) {
    final c = src[sp];
    if (c != kc) {
      out[dp++] = c;
      sp++;
      continue;
    }
    if (src[sp + 1] == kc) {
      out[dp++] = kc;
      sp += 2;
      continue;
    }
    var code = src[sp + 1];
    if (code > kc) code--;
    sp += 2;
    var conbo = code >> 3;
    if ((code & 4) != 0) conbo |= src[sp++] << 5;
    conbo += 4;
    int index;
    switch (code & 3) {
      case 0:
        index = src[sp];
        sp += 1;
        break;
      case 1:
        index = src[sp] | src[sp + 1] << 8;
        sp += 2;
        break;
      default:
        index = src[sp] | src[sp + 1] << 8 | src[sp + 2] << 16;
        sp += 3;
    }
    index++;
    var s = dp - index;
    for (var k = 0; k < conbo; k++) {
      out[dp++] = out[s++];
    }
  }
  return out;
}

class WolfEntry {
  final String path; // 区切りは '/'
  final int nameAddr, dirAddr, data, size, psize, hsize;
  WolfEntry(this.path, this.nameAddr, this.dirAddr, this.data, this.size, this.psize, this.hsize);
}

class WolfArchive {
  final String filePath;
  late final RandomAccessFile _f;
  late final Uint8List _hb;
  late final int _dataStart, _ftab, _dtab, _hkb, cryptVersion;
  late final bool _noKey;
  late final List<int> _keyStr;
  final Map<String, WolfEntry> entries = {}; // 小文字のパス → 項目

  WolfArchive._(this.filePath);

  static Future<WolfArchive> open(String path) async {
    final a = WolfArchive._(path);
    await a._init();
    return a;
  }

  Future<void> _init() async {
    _f = await File(filePath).open();
    final size = await _f.length();
    final h = await _f.read(64);
    final bd = ByteData.sublistView(h);
    if (bd.getUint16(0, Endian.little) != 0x5844 || bd.getUint16(2, Endian.little) != 8) {
      throw FormatException('対応していないアーカイブ: $filePath');
    }
    final headSize = bd.getUint32(4, Endian.little);
    _dataStart = bd.getInt64(8, Endian.little);
    final nameStart = bd.getInt64(16, Endian.little);
    _ftab = bd.getInt64(24, Endian.little);
    _dtab = bd.getInt64(32, Endian.little);
    final flags = bd.getUint32(44, Endian.little);
    _hkb = h[48];
    cryptVersion = flags >> 16;
    final k = cryptVersion == 0 ? ascii.encode(_key225) : _keys[cryptVersion];
    if (k == null) {
      throw FormatException('未対応の暗号バージョン 0x${cryptVersion.toRadixString(16)}（ウディタ3.31以降）');
    }
    _keyStr = k.length > 63 ? k.sublist(0, 63) : k;
    _noKey = (flags & 1) != 0;
    final key = _noKey ? null : _keyCreate(_keyStr);
    if ((flags & 2) != 0) {
      await _f.setPosition(64);
      final b = await _f.read(headSize);
      _keyConv(b, 0, key);
      _hb = b;
    } else {
      await _f.setPosition(nameStart);
      final raw = await _f.read(size - nameStart);
      _keyConv(raw, 0, key);
      _hb = lzDecode(huffmanDecode(raw));
    }
    _walk(0, '');
  }

  int _u64(int o) => ByteData.sublistView(_hb).getInt64(o, Endian.little);
  int _u16(int o) => _hb[o] | _hb[o + 1] << 8;

  List<int> _name(int addr, {bool upper = false}) {
    final pn = _u16(addr);
    final off = addr + 4 + (upper ? 0 : pn * 4);
    var e = off;
    while (_hb[e] != 0) {
      e++;
    }
    return _hb.sublist(off, e);
  }

  void _walk(int daddr, String prefix) {
    final o = _dtab + daddr;
    final num = _u64(o + 16), fhead = _u64(o + 24);
    for (var i = 0; i < num; i++) {
      final fa = _ftab + fhead + i * 72;
      final naddr = _u64(fa), attr = _u64(fa + 8);
      final d2 = _u64(fa + 40), dsize = _u64(fa + 48), psize = _u64(fa + 56), hsize = _u64(fa + 64);
      final nm = sjisDecode(_name(naddr));
      if ((attr & 0x10) != 0) {
        _walk(d2, '$prefix$nm/');
      } else {
        final p = '$prefix$nm';
        entries[p.toLowerCase()] = WolfEntry(p, naddr, daddr, d2, dsize, psize, hsize);
      }
    }
  }

  Uint8List _fileKey(WolfEntry e) {
    final s = <int>[..._keyStr, ..._name(e.nameAddr, upper: true)];
    var d = e.dirAddr;
    while (true) {
      final o = _dtab + d;
      final myaddr = _u64(o), paddr = _u64(o + 8);
      if (paddr == _none64) break;
      s.addAll(_name(_u64(_ftab + myaddr), upper: true));
      d = paddr;
    }
    return _keyCreate(s);
  }

  Future<Uint8List> _readAt(int pos, int n, int keyPos, Uint8List? key) async {
    await _f.setPosition(pos);
    final b = await _f.read(n);
    _keyConv(b, keyPos, key);
    return b;
  }

  // 同時に読むとファイル位置が混ざるので順番に処理する
  Future<void> _lock = Future.value();

  Future<Uint8List> read(WolfEntry e) {
    final c = _lock.then((_) => _read(e));
    _lock = c.then((_) {}, onError: (_) {});
    return c;
  }

  Future<Uint8List> _read(WolfEntry e) async {
    if (e.size == 0) return Uint8List(0);
    final key = _noKey ? null : _fileKey(e);
    final kb = _hkb * 1024;
    var pos = _dataStart + e.data;
    if (e.psize != _none64) {
      Uint8List lz;
      if (e.hsize != _none64) {
        final hd = huffmanDecode(await _readAt(pos, e.hsize, e.size, key));
        if (_hkb != 0xFF && e.psize > kb * 2) {
          final mid = await _readAt(pos + e.hsize, e.psize - kb * 2, e.size + e.hsize, key);
          lz = Uint8List(e.psize)
            ..setRange(0, kb, hd)
            ..setRange(kb, kb + mid.length, mid)
            ..setRange(e.psize - kb, e.psize, hd, kb);
        } else {
          lz = hd;
        }
      } else {
        lz = await _readAt(pos, e.psize, e.size, key);
      }
      return _stripGuard(lzDecode(lz));
    }
    if (e.hsize != _none64) {
      final hd = huffmanDecode(await _readAt(pos, e.hsize, e.size, key));
      if (_hkb != 0xFF && e.size > kb * 2) {
        final mid = await _readAt(pos + e.hsize, e.size - kb * 2, e.size + e.hsize, key);
        return Uint8List(e.size)
          ..setRange(0, kb, hd)
          ..setRange(kb, kb + mid.length, mid)
          ..setRange(e.size - kb, e.size, hd, kb);
      }
      return _stripGuard(hd);
    }
    return _stripGuard(await _readAt(pos, e.size, e.size, key));
  }

  // 一部のデータの先頭に付く「取り出し禁止」の注意書き（62バイト）を外す
  static final _guard = ascii.encode('Extracting data from encrypted files violates the guidelines.');
  Uint8List _stripGuard(Uint8List d) {
    if (d.length < 62) return d;
    for (var i = 0; i < 61; i++) {
      if (d[i] != _guard[i]) return d;
    }
    return d[61] == 0 ? Uint8List.sublistView(d, 62) : d;
  }

  Future<void> close() => _f.close();
}

/// 複数の .wolf と、展開済みフォルダ（Data/ 直下のファイル）をまとめて扱う。
class WolfFs {
  final String dataDir;
  final List<WolfArchive> archives = [];
  WolfFs(this.dataDir);
  final List<String> errors = [];
  int seen = 0;

  static Future<WolfFs> open(String dataDir) async {
    final fs = WolfFs(dataDir);
    final dir = Directory(dataDir);
    final names = <String>[];
    try {
      for (final f in dir.listSync(followLinks: true)) {
        names.add(f.path.split('/').last);
      }
    } catch (e) {
      fs.errors.add('一覧の取得: $e');
    }
    fs.seen = names.length;
    // 種類（File/Link など）は見ずに、名前が .wolf なら開いてみる
    for (final n in names) {
      if (!n.toLowerCase().endsWith('.wolf')) continue;
      final path = '$dataDir/$n';
      try {
        fs.archives.add(await WolfArchive.open(path));
      } catch (e) {
        fs.errors.add('$n: $e');
      }
    }
    // 一覧に出なかった標準の書庫も、名前を決め打ちで開いてみる
    for (final n in const ['BGM.wolf', 'エフェクト.wolf', '効果音.wolf', 'キャラチップ.wolf', 'システム画像.wolf']) {
      if (names.contains(n)) continue;
      final f = File('$dataDir/$n');
      if (!f.existsSync()) continue;
      fs.errors.add('$n は一覧に出ないが存在する');
      try {
        fs.archives.add(await WolfArchive.open(f.path));
      } catch (e) {
        fs.errors.add('$n: $e');
      }
    }
    return fs;
  }

  /// [path] は Data/ からの相対パス（例: "BasicData/Game.dat"、"マップデータ/森.png"）
  Future<Uint8List?> read(String path) async {
    path = path.replaceAll('\\', '/');
    if (path.toLowerCase().startsWith('data/')) path = path.substring(5);
    // 展開済みのファイルがあればそちらを優先（ウディタ本体と同じ）
    final loose = File('$dataDir/$path');
    if (await loose.exists()) return loose.readAsBytes();
    final i = path.indexOf('/');
    if (i > 0) {
      final top = path.substring(0, i).toLowerCase();
      final rest = path.substring(i + 1).toLowerCase();
      for (final a in archives) {
        final base = a.filePath.split('/').last;
        if (base.toLowerCase() == '$top.wolf') {
          final e = a.entries[rest];
          if (e != null) return a.read(e);
        }
      }
    }
    for (final a in archives) {
      final e = a.entries[path.toLowerCase()];
      if (e != null) return a.read(e);
    }
    return null;
  }
}
