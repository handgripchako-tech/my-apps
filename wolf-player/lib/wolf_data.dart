// ウディタのデータファイル（Game.dat / DataBase / マップ / タイルセット / コモンイベント）の読み込み。
// 形式は WolfTL（MIT）と実データの確認から。UTF-8 版（ウディタ3系）とSJIS版（2系）の両方を読む。
import 'dart:convert';
import 'dart:typed_data';

import 'sjis.dart';

class Rd {
  final Uint8List d;
  final ByteData _b;
  int o;
  bool utf8Mode;
  Rd(this.d, [this.o = 0, this.utf8Mode = true]) : _b = ByteData.sublistView(d);
  int b() => d[o++];
  int i() {
    final v = _b.getInt32(o, Endian.little);
    o += 4;
    return v;
  }

  int u() {
    final v = _b.getUint32(o, Endian.little);
    o += 4;
    return v;
  }

  int peekI() => _b.getInt32(o, Endian.little);
  Uint8List raw(int n) {
    final v = Uint8List.sublistView(d, o, o + n);
    o += n;
    return v;
  }

  String s() {
    final n = u();
    var e = o + n;
    final st = o;
    o += n;
    if (n > 0 && d[e - 1] == 0) e--;
    final bytes = Uint8List.sublistView(d, st, e);
    return utf8Mode ? utf8.decode(bytes, allowMalformed: true) : sjisDecode(bytes);
  }

  bool get eof => o >= d.length;
}

/// ファイル先頭の "WOLF" マークから UTF-8 版か判定する（"WOLFU"/"OLUF" などに U が入る）
bool detectUtf8(Uint8List d) {
  final n = d.length < 24 ? d.length : 24;
  for (var i = 0; i < n; i++) {
    if (d[i] == 0x55) return true; // 'U'
  }
  return false;
}

class RouteCmd {
  final int id;
  final List<int> args;
  RouteCmd(this.id, this.args);
}

RouteCmd _route(Rd r) {
  final id = r.b();
  final n = r.b();
  final a = [for (var k = 0; k < n; k++) r.i()];
  r.o += 2; // 01 00
  return RouteCmd(id, a);
}

class Cmd {
  final int code;
  final List<int> args;
  final int indent;
  final List<String> strs;
  final int moveFlags;
  final List<RouteCmd>? route;
  Cmd(this.code, this.args, this.indent, this.strs, this.moveFlags, this.route);
}

Cmd _command(Rd r, bool v35) {
  final n = r.b() - 1;
  final code = r.i();
  final args = [for (var k = 0; k < n; k++) r.i()];
  final ind = r.b();
  final sn = r.b();
  final ss = [for (var k = 0; k < sn; k++) r.s()];
  final t = r.b();
  var fl = 0;
  List<RouteCmd>? rt;
  if (t == 1) {
    r.o += 5;
    fl = r.b();
    final rc = r.u();
    rt = [for (var k = 0; k < rc; k++) _route(r)];
  }
  if (v35) {
    final k = r.b();
    r.o += k;
  }
  return Cmd(code, args, ind, ss, fl, rt);
}

class EvPage {
  String graphic;
  int dir, frame, opacity, renderMode;
  Uint8List cond, move;
  int flags, routeFlags, features, shadow, colW, colH;
  List<RouteCmd> route;
  List<Cmd> cmds;
  EvPage(this.graphic, this.dir, this.frame, this.opacity, this.renderMode, this.cond, this.move, this.flags, this.routeFlags,
      this.route, this.cmds, this.features, this.shadow, this.colW, this.colH);
  /// 起動条件（0:決定キー 1:自動 2:並列 3:接触 4:イベント接触）
  int get trigger => cond.isEmpty ? 0 : cond[0];
  /// 出現条件 k（0..3）: (有効か, 比べ方, 変数, 値)
  (bool, int, int, int) condAt(int k) {
    final bd = ByteData.sublistView(cond);
    final ob = cond[1 + k];
    return ((ob & 1) != 0, ob >> 4, bd.getInt32(5 + k * 4, Endian.little), bd.getInt32(21 + k * 4, Endian.little));
  }

  /// グラフィックがタイル番号のとき（文字列が空でチップ指定）
  int get tileId => frame; // 簡易
}

EvPage _page(Rd r, bool v35) {
  r.i();
  final g = r.s();
  final dir = r.b(), fr = r.b(), op = r.b(), rm = r.b();
  final cond = Uint8List.fromList(r.raw(1 + 4 + 16 + 16));
  final mov = Uint8List.fromList(r.raw(4));
  final flags = r.b(), rfl = r.b();
  final rc = r.u();
  final rt = [for (var k = 0; k < rc; k++) _route(r)];
  final cc = r.u();
  final cmds = [for (var k = 0; k < cc; k++) _command(r, v35)];
  final feat = r.i();
  final sh = r.b(), cw = r.b(), ch = r.b();
  if (feat > 3) r.b();
  r.b(); // 0x7A
  return EvPage(g, dir, fr, op, rm, cond, mov, flags, rfl, rt, cmds, feat, sh, cw, ch);
}

class MapEvent {
  final int id;
  final String name;
  final int x, y;
  final List<EvPage> pages;
  MapEvent(this.id, this.name, this.x, this.y, this.pages);
}

class WolfMap {
  final int tileset, width, height, layers;
  final Int32List? tiles; // [layer][x][y]
  final List<MapEvent> events;
  WolfMap(this.tileset, this.width, this.height, this.layers, this.tiles, this.events);

  int tile(int layer, int x, int y) {
    final t = tiles;
    if (t == null || x < 0 || y < 0 || x >= width || y >= height) return 0;
    return t[layer * width * height + x * height + y];
  }

  static WolfMap parse(Uint8List d) {
    final r = Rd(d, 20, detectUtf8(d));
    final ver = r.i();
    r.b();
    r.s();
    final ts = r.i(), w = r.i(), h = r.i();
    r.i(); // イベント数
    var layers = 3;
    final v35 = ver >= 0x67;
    if (v35) {
      r.i();
      layers = r.i();
    }
    Int32List? tiles;
    if (r.peekI() == -1) {
      r.o += 4;
    } else {
      final n = w * h * layers;
      tiles = Int32List(n);
      final bd = ByteData.sublistView(d);
      for (var k = 0; k < n; k++) {
        tiles[k] = bd.getInt32(r.o + k * 4, Endian.little);
      }
      r.o += n * 4;
    }
    final evs = <MapEvent>[];
    while (!r.eof) {
      final ind = r.b();
      if (ind != 0x6F) break;
      r.o += 4;
      final id = r.i();
      final nm = r.s();
      final x = r.i(), y = r.i();
      r.i();
      r.o += 4;
      final pages = <EvPage>[];
      while (true) {
        final k = r.b();
        if (k != 0x79) break;
        pages.add(_page(r, v35));
      }
      evs.add(MapEvent(id, nm, x, y, pages));
    }
    return WolfMap(ts, w, h, layers, tiles, evs);
  }
}

class TileSet {
  final String name, base;
  final List<String> autos;
  final Uint8List tags;
  final List<int> flags;
  TileSet(this.name, this.base, this.autos, this.tags, this.flags);

  /// タイルの通行設定（無いときは0）
  int flagOf(int v) {
    int i;
    if (v >= 100000) {
      // 1xxxxx は「空」、2xxxxx からがオートタイル1枚目（flags[1]）
      i = v ~/ 100000 - 1;
    } else {
      i = autoSlots + v;
    }
    return i >= 0 && i < flags.length ? flags[i] : 0;
  }

  int get autoSlots => autos.length + 1;

  /// 空のマス（1xxxxx）か
  static bool isEmpty(int v) => v >= 100000 && v < 200000;

  /// 古い版（2.0x）の TileSetData.dat は暗号化されている。
  /// 先頭10バイトのうち 0/3/9 番目を種に、1・2・5 バイトおきに乱数（MSVC の rand）の上位ビットで XOR
  static Uint8List decryptIfNeeded(Uint8List d) {
    if (d.length < 11 || (d[1] == 0x57 && d[4] == 0x4f) || (d[0] == 0 && d[1] == 0)) return d;
    final o = Uint8List.fromList(d);
    const steps = [1, 2, 5];
    final seeds = [d[0], d[3], d[9]];
    for (var k = 0; k < 3; k++) {
      var st = seeds[k];
      for (var j = 10; j < o.length; j += steps[k]) {
        st = (st * 0x343FD + 0x269EC3) & 0xFFFFFFFF;
        o[j] ^= (((st >> 16) & 0x7FFF) >> 12) & 0xFF;
      }
    }
    return o;
  }

  static List<TileSet> parseAll(Uint8List d) {
    d = decryptIfNeeded(d);
    final r = Rd(d, 10, detectUtf8(d));
    r.b();
    final n = r.u();
    final out = <TileSet>[];
    for (var k = 0; k < n; k++) {
      final name = r.s();
      final base = r.s();
      // オートタイル画像の数は版で違う（15 or 31）。文字列が続く間だけ読む
      final autos = <String>[];
      while (r.d[r.o] != 0xFF && autos.length < 64) {
        autos.add(r.s());
      }
      r.b();
      final tags = Uint8List.fromList(r.raw(r.u()));
      r.b();
      final fc = r.u();
      final fl = [for (var j = 0; j < fc; j++) r.u()];
      out.add(TileSet(name, base, autos, tags, fl));
    }
    return out;
  }
}

class DbType {
  final String name;
  final List<String> fields;
  final List<String> dataNames;
  final List<int> fieldIdx = [];
  final List<List<int>> ints = [];
  final List<List<String>> strs = [];
  /// 項目ごとの初期値（数値）。データが無い行を読んだとき・書いて増やすときに使う
  final List<int> defaults = [];
  DbType(this.name, this.fields, this.dataNames);

  /// 項目数を超えた番号への読み書き（ランダムダンジョンが60×60を1行に詰めて使う）
  final Map<int, Object> extra = {};
  static int _xk(int row, int f) => row * 100000 + f;

  /// 行 row まで、初期値の行を足す（本物は表の外に書くと増える）
  void _grow(int row) {
    if (row < 0 || row >= 10000) return;
    final ni = fieldIdx.where((x) => x < 2000).length, ns = fieldIdx.length - ni;
    while (ints.length <= row) {
      final iv = List<int>.filled(ni, 0);
      for (var f = 0; f < fieldIdx.length; f++) {
        final x = fieldIdx[f];
        if (x < 2000 && x - 1000 >= 0 && x - 1000 < ni) iv[x - 1000] = f < defaults.length ? defaults[f] : 0;
      }
      ints.add(iv);
      strs.add(List<String>.filled(ns, ''));
    }
  }

  Object? _defaultAt(int f) {
    if (f < 0 || f >= fieldIdx.length) return null;
    if (fieldIdx[f] >= 2000) return '';
    return f < defaults.length ? defaults[f] : 0;
  }

  int get count => ints.length;

  /// フィールド番号 f の値（数値）。文字列フィールドなら 0
  int intAt(int row, int f) {
    if (row < 0 || row >= ints.length || f < 0 || f >= fieldIdx.length) return 0;
    final x = fieldIdx[f];
    if (x >= 2000) return 0;
    final i = x - 1000;
    return i < ints[row].length ? ints[row][i] : 0;
  }

  String strAt(int row, int f) {
    if (row < 0 || row >= strs.length || f < 0 || f >= fieldIdx.length) return '';
    final x = fieldIdx[f];
    if (x < 2000) return '';
    final i = x - 2000;
    return i < strs[row].length ? strs[row][i] : '';
  }

  String dataName(int row) => row < dataNames.length ? dataNames[row] : '';

  /// 項目 f の値（数値なら int、文字列なら String、範囲外なら null）
  Object? getAt(int row, int f) {
    if (f >= fieldIdx.length && f < 100000 && row >= 0 && row < 10000) return extra[_xk(row, f)] ?? 0;
    if (row >= ints.length && row < 10000) return _defaultAt(f);
    if (row < 0 || row >= ints.length || f < 0 || f >= fieldIdx.length) return null;
    final x = fieldIdx[f];
    if (x >= 2000) {
      final i = x - 2000;
      return i < strs[row].length ? strs[row][i] : '';
    }
    final i = x - 1000;
    return i >= 0 && i < ints[row].length ? ints[row][i] : 0;
  }

  bool isStrField(int f) => f >= 0 && f < fieldIdx.length && fieldIdx[f] >= 2000;

  // 読み込んだときの値（「初期化」で戻す先）
  List<List<int>>? _oi;
  List<List<String>>? _os;
  void keepOriginal() {
    _oi = [for (final r in ints) [...r]];
    _os = [for (final r in strs) [...r]];
  }

  /// 全部を読み込んだときの状態に戻す（増えた行・はみ出た項目も消す）
  void resetAll() {
    extra.clear();
    if (_oi == null) return;
    ints
      ..clear()
      ..addAll([for (final r in _oi!) [...r]]);
    strs
      ..clear()
      ..addAll([for (final r in _os!) [...r]]);
  }

  /// 行 row の項目 f（f<0 なら全部）を読み込んだときの値に戻す
  void resetAt(int row, int f) {
    if (row < 0 || row >= ints.length || _oi == null) return;
    final oi = _oi!, os = _os!;
    if (row >= oi.length) {
      // 後から増えた行は初期値に
      for (var g = 0; g < fieldIdx.length; g++) {
        if (f >= 0 && g != f) continue;
        final d = _defaultAt(g);
        if (d != null) setAt(row, g, d);
      }
      return;
    }
    if (f < 0) {
      if (row < oi.length) ints[row] = [...oi[row]];
      if (row < os.length) strs[row] = [...os[row]];
      return;
    }
    if (f >= fieldIdx.length) return;
    final x = fieldIdx[f];
    if (x >= 2000) {
      final i = x - 2000;
      if (row < os.length && i < os[row].length && i < strs[row].length) strs[row][i] = os[row][i];
    } else {
      final i = x - 1000;
      if (row < oi.length && i >= 0 && i < oi[row].length && i < ints[row].length) ints[row][i] = oi[row][i];
    }
  }

  void setAt(int row, int f, Object v) {
    if (f >= fieldIdx.length && f < 100000 && row >= 0 && row < 10000) {
      extra[_xk(row, f)] = v;
      return;
    }
    if (row >= ints.length && f >= 0 && f < fieldIdx.length) _grow(row);
    if (row < 0 || row >= ints.length || f < 0 || f >= fieldIdx.length) return;
    final x = fieldIdx[f];
    if (x >= 2000) {
      final i = x - 2000;
      if (i < strs[row].length) strs[row][i] = v is String ? v : '$v';
    } else {
      final i = x - 1000;
      if (i >= 0 && i < ints[row].length) ints[row][i] = v is int ? v : (int.tryParse('$v') ?? 0);
    }
  }
}

class WolfDb {
  final List<DbType> types;
  WolfDb(this.types);

  static WolfDb parse(Uint8List dat, Uint8List proj) {
    final u8 = detectUtf8(dat);
    final p = Rd(proj, 0, u8);
    final types = <DbType>[];
    final tn = p.u();
    for (var k = 0; k < tn; k++) {
      final name = p.s();
      final fields = [for (var j = 0, n = p.u(); j < n; j++) p.s()];
      final datas = [for (var j = 0, n = p.u(); j < n; j++) p.s()];
      p.s();
      p.raw(p.u());
      for (var j = 0, n = p.u(); j < n; j++) {
        p.s();
      }
      for (var j = 0, n = p.u(); j < n; j++) {
        for (var q = 0, m = p.u(); q < m; q++) {
          p.s();
        }
      }
      for (var j = 0, n = p.u(); j < n; j++) {
        for (var q = 0, m = p.u(); q < m; q++) {
          p.i();
        }
      }
      final defs = [for (var j = 0, n = p.u(); j < n; j++) p.i()];
      types.add(DbType(name, fields, datas)..defaults.addAll(defs));
    }
    final r = Rd(dat, 10, u8);
    r.b();
    r.u();
    for (final t in types) {
      r.o += 4; // FE FF FF FF
      final u1 = r.u();
      final fs = r.u();
      if (u1 == 0x1D4C0) r.s();
      for (var j = 0; j < fs; j++) {
        t.fieldIdx.add(r.u());
      }
      final dn = r.u();
      final ni = t.fieldIdx.where((x) => x < 2000).length;
      final ns = fs - ni;
      for (var j = 0; j < dn; j++) {
        t.ints.add([for (var q = 0; q < ni; q++) r.i()]);
        t.strs.add([for (var q = 0; q < ns; q++) r.s()]);
      }
    }
    return WolfDb(types);
  }
}

class CommonEvent {
  final int id;
  final String name;
  final List<Cmd> cmds;
  /// 起動条件: 0 呼び出しのみ / 1 自動 / 2 並列 / 3 並列（常時）
  final int trigger;
  final int condOp, condVar, condVal;
  /// 返り値に使うセルフ変数の番号（-1 なし）
  final int retIdx;
  CommonEvent(this.id, this.name, this.cmds, this.trigger, this.condOp, this.condVar, this.condVal, this.retIdx);
}

List<CommonEvent> parseCommonEvents(Uint8List d) {
  final r = Rd(d, 10, detectUtf8(d));
  final ver = r.b();
  final v35 = ver == 0x93 || ver == 0xCC;
  final n = r.u();
  final out = <CommonEvent>[];
  for (var k = 0; k < n; k++) {
    r.b(); // 8E
    r.i();
    final h = Uint8List.fromList(r.raw(11));
    final hb = ByteData.sublistView(h);
    final name = r.s();
    final cc = r.u();
    final cmds = [for (var j = 0; j < cc; j++) _command(r, v35)];
    r.s();
    r.s();
    r.b(); // 8F
    for (var j = 0, m = r.u(); j < m; j++) {
      r.s();
    }
    r.raw(r.u());
    for (var j = 0, m = r.u(); j < m; j++) {
      for (var q = 0, mm = r.u(); q < mm; q++) {
        r.s();
      }
    }
    for (var j = 0, m = r.u(); j < m; j++) {
      for (var q = 0, mm = r.u(); q < mm; q++) {
        r.i();
      }
    }
    r.raw(0x1D);
    for (var j = 0; j < 100; j++) {
      r.s();
    }
    r.b(); // 91
    r.s();
    var ret = -1;
    final ind = r.b();
    if (ind == 0x92) {
      r.s();
      ret = r.i();
      r.b();
    }
    out.add(CommonEvent(k, name, cmds, h[0] & 0x0f, h[0] >> 4, hb.getInt32(1, Endian.little), hb.getInt32(5, Endian.little), ret));
  }
  return out;
}

class GameInfo {
  String title = '';
  /// キャラチップのアニメが5パターン（1方向6コマ）か。設定バイト列の [19] が 1（悠遠物語で確認）
  bool fivePat = false;
  String version = '';
}

GameInfo parseGameDat(Uint8List d) {
  final g = GameInfo();
  try {
    final r = Rd(d, 10, detectUtf8(d));
    final set = r.raw(r.u());
    g.fivePat = set.length > 19 && set[19] == 1;
    final sc = r.u();
    g.title = r.s();
    r.s(); // 0000-0000
    r.raw(r.u());
    for (var k = 0; k < 5; k++) {
      r.s();
    }
    if (sc >= 9) g.version = r.s().trim();
  } catch (_) {}
  return g;
}
