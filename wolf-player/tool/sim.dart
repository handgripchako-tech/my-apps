// 画面なしでプレーヤーの中身（wolf_interp.dart）を動かして、流れをログに出す道具。
//
//   dart run tool/sim.dart <Dataフォルダ> "<操作>"
//
// 操作（空白区切り）:
//   fN    N フレーム進める
//   z     決定（文章を閉じる・選択肢を決める・目の前を調べる）
//   x     キャンセル
//   c     キャンセル（攻撃）を 1 フレーム押す
//   L8 R8 U8 D8   その方向を N フレーム押し続ける
//   XN    キャンセル（攻撃）を N フレーム押し続ける
//   MN    最大 N フレーム、文章が出たら決定で送り、選択肢は 1 番目を選ぶ
//   cK    選択肢 K 番（0始まり）を選ぶ
//   s     いまの様子を出す
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../lib/wolf_archive.dart';
import '../lib/wolf_data.dart';
import '../lib/wolf_interp.dart';
import '../lib/sjis.dart';

class Sim implements WolfHost {
  late WolfFs fs;
  WolfDb? sysDb, db, cdb;
  List<TileSet> tilesets = [];
  List<CommonEvent> commons = [];
  late WolfRuntime r;
  WolfMap? map;
  TileSet? ts;
  int frame = 0;
  int holdDir = 0;
  bool holdOk = false, holdCancel = false;
  String? lastMsg;
  List<String>? lastChoices;
  int lastMap = -1;
  final Set<String> seenLog = {};

  Future<Uint8List?> read(String p) => fs.read(p);

  Future<void> load(String dir) async {
    fs = await WolfFs.open(dir);
    Future<Uint8List?> basic(String n) => read('BasicData/$n');
    Future<WolfDb?> dbOf(String n) async {
      final a = await basic('$n.dat'), b = await basic('$n.project');
      if (a == null || b == null) return null;
      return WolfDb.parse(a, b);
    }

    sysDb = await dbOf('SysDatabase');
    db = await dbOf('DataBase');
    cdb = await dbOf('CDataBase');
    final t = await basic('TileSetData.dat');
    if (t != null) tilesets = TileSet.parseAll(t);
    final c = await basic('CommonEvent.dat');
    if (c != null) commons = parseCommonEvents(c);
    r = WolfRuntime(this, db!, cdb!, sysDb!, commons);
    final st = sysDb!.types[7];
    r.pendingMap = (st.intAt(0, 0), st.intAt(0, 1), st.intAt(0, 2));
  }

  // ---- WolfHost
  @override
  Future<String?> readText(String path) async {
    final b = await read(path);
    if (b == null) return null;
    try {
      return utf8.decode(b, allowMalformed: true);
    } catch (_) {
      return sjisDecode(b);
    }
  }

  @override
  int charInfo(int who, int field) {
    final a = who == -1 ? r.hero : r.actors[who];
    if (a == null) return 0;
    switch (field) {
      case 0:
        return a.x;
      case 1:
        return a.y;
      case 2:
        return a.x * 2;
      case 3:
        return a.y * 2;
      case 5:
        return a.dir;
      case 6:
        return ((a.x + a.ox) * 32 + 16).round();
      case 7:
        return ((a.y + a.oy) * 32 + 32).round();
      case 10:
        return a.id;
      case 17:
        return a.moving ? 1 : 0;
    }
    return 0;
  }

  bool _tileBlocked(int x, int y) {
    final m = map;
    if (m == null) return true;
    if (x < 0 || y < 0 || x >= m.width || y >= m.height) return true;
    final t = ts;
    if (t == null || m.tiles == null) return false;
    for (var l = m.layers - 1; l >= 0; l--) {
      final v = m.tile(l, x, y);
      if (v == 100000) continue;
      final f = t.flagOf(v);
      if ((f & 0x210) != 0) continue;
      return (f & 0x0F) == 0x0F;
    }
    return false;
  }

  bool _blocked(int x, int y) {
    final m = map;
    if (m == null) return true;
    if (_tileBlocked(x, y)) return true;
    for (final e in m.events) {
      final a = r.actors[e.id];
      if (a == null || a.x != x || a.y != y || a.through || r.erased.contains(e.id)) continue;
      final p = r.pageOf(e);
      if (p != null && (a.graphic ?? p.graphic).isNotEmpty && p.trigger != 3) return true;
    }
    return false;
  }

  @override
  bool tilePassable(int x, int y) => !_tileBlocked(x, y);

  @override
  String charGraphic(int n) {
    final t = sysDb!.types;
    return t.length < 9 ? '' : t[8].strAt(n, 0);
  }

  @override
  void playSound(int kind, String file, int volume, int tempo, int loopMs) {}

  @override
  void storeChanged() {}

  @override
  int get mapWidth => map?.width ?? 0;
  @override
  int get mapHeight => map?.height ?? 0;

  // ---- マップ
  Future<void> openMap(int id, int x, int y) async {
    final t = sysDb!.types[0];
    if (id < 0 || id >= t.count) {
      out('!! マップ $id がない');
      return;
    }
    final f = t.strAt(id, 0).replaceAll('\\', '/');
    final b = await read(f);
    if (b == null) {
      out('!! マップが読めない $f');
      return;
    }
    final mp = WolfMap.parse(b);
    map = mp;
    ts = mp.tileset >= 0 && mp.tileset < tilesets.length ? tilesets[mp.tileset] : null;
    r.setMap(id, mp);
    r.hero.x = x < 0 ? mp.width ~/ 2 : x;
    r.hero.y = y < 0 ? mp.height ~/ 2 : y;
    r.hero.ox = r.hero.oy = 0;
    out('== マップ $id ${t.dataName(id)} ($f) 主人公 ${r.hero.x},${r.hero.y}');
  }

  void action() {
    final m = map;
    if (m == null || r.busy) return;
    final h = r.hero;
    final fx = h.x + (h.dir == 4 ? -1 : h.dir == 6 ? 1 : 0);
    final fy = h.y + (h.dir == 8 ? -1 : h.dir == 2 ? 1 : 0);
    for (final (x, y) in [(h.x, h.y), (fx, fy)]) {
      for (final e in m.events) {
        final a = r.actors[e.id];
        if (a == null || a.x != x || a.y != y || r.erased.contains(e.id)) continue;
        final p = r.pageOf(e);
        if (p != null && p.trigger == 0 && p.cmds.length > 1) {
          out('調べる EV${e.id}');
          r.startEvent(e, p);
          return;
        }
      }
    }
  }

  bool touch(int x, int y) {
    final m = map;
    if (m == null) return false;
    for (final e in m.events) {
      final a = r.actors[e.id];
      if (a == null || a.x != x || a.y != y || r.erased.contains(e.id)) continue;
      final p = r.pageOf(e);
      if (p != null && (p.trigger == 3 || p.trigger == 4) && p.cmds.length > 1) {
        out('触れる EV${e.id}');
        r.startEvent(e, p);
        return true;
      }
    }
    return false;
  }

  // ---- 1フレーム（main.dart の _logic と同じ流れ）
  Future<void> step() async {
    frame++;
    // ファイル読み込み（Future）を進めるため、毎フレーム一度イベントループに戻る
    await Future<void>.delayed(Duration.zero);
    r.heldDir = holdDir;
    r.heldOk = holdOk;
    r.heldCancel = holdCancel;
    final h = r.hero;
    if (map != null && !h.moving && h.route == null && holdDir != 0 && (!r.busy || (r.heroFree && r.message == null && r.choices == null))) {
      final d = holdDir;
      h.dir = d;
      h.step = 0.125;
      final nx = h.x + (d == 4 ? -1 : d == 6 ? 1 : 0);
      final ny = h.y + (d == 8 ? -1 : d == 2 ? 1 : 0);
      if (!_blocked(nx, ny)) {
        h.ox = (h.x - nx).toDouble();
        h.oy = (h.y - ny).toDouble();
        h.x = nx;
        h.y = ny;
      } else {
        touch(nx, ny);
      }
    }
    r.update();
    if (r.hero.arrived && !r.busy && r.hero.route == null) touch(r.hero.x, r.hero.y);
    r.tilesChanged = false;
    final tr = r.tilesetReq;
    if (tr != null) {
      r.tilesetReq = null;
      if (tr >= 0 && tr < tilesets.length) ts = tilesets[tr];
      out('タイルセット → $tr');
    }
    final pm = r.pendingMap;
    if (pm != null) {
      await openMap(pm.$1, pm.$2, pm.$3);
      r.mapLoaded();
    }
    if (r.ended) {
      r.ended = false;
      out('!! ゲーム終了/タイトルへ (toTitle=${r.toTitle})');
    }
    watch();
  }

  void watch() {
    if (r.message != lastMsg) {
      lastMsg = r.message;
      if (lastMsg != null) out('文章[顔${r.vars[9000000]}] ${plainText(lastMsg!).replaceAll('\n', ' / ')}');
    }
    final ch = r.choices;
    if (ch != lastChoices) {
      lastChoices = ch;
      if (ch != null) out('選択肢 ${[for (var i = 0; i < ch.length; i++) '$i:${plainText(ch[i])}'].join(' | ')}');
    }
    for (final l in r.log) {
      if (seenLog.add(l)) out('log: $l');
    }
  }

  void out(String s) => stdout.writeln('f$frame $s');

  void ok() {
    if (r.message != null) {
      r.closeMessage();
      return;
    }
    if (r.choices != null) {
      r.choose(r.choiceIdx);
      return;
    }
    r.press(ok: true);
    if (!r.busy) action();
  }

  void cancel() {
    if (r.choices != null && r.choiceCancel != 1) {
      r.choose(-1);
      return;
    }
    r.press(cancel: true);
  }

  void snapshot() {
    final h = r.hero;
    out('-- 様子: マップ${r.mapId} 主人公(${h.x},${h.y}) 向き${h.dir} busy=${r.busy}${r.status}');
    final m = map;
    if (m != null) {
      for (final e in m.events) {
        final a = r.actors[e.id];
        if (a == null) continue;
        final p = r.pageOf(e);
        final pi = p == null ? -1 : e.pages.indexOf(p);
        final g = a.graphic ?? p?.graphic ?? '';
        final self = [for (var k = 0; k < 10; k++) r.get(1000000 + e.id * 10 + k, null)];
        if (g.isEmpty && self.every((v) => v == 0)) continue;
        out('   EV${e.id} ${e.name} p$pi (${a.x},${a.y}) g=$g op=${a.opacity.round()} self=$self${r.erased.contains(e.id) ? ' 消去' : ''}');
      }
    }
    final ks = r.pics.keys.toList()..sort();
    out('   ピクチャ ${ks.length}枚: ${[for (final k in ks.take(30)) '$k:${r.pics[k]!.file.isEmpty ? r.pics[k]!.text.replaceAll('\n', ' ') : r.pics[k]!.file}'].join(', ')}');
  }

  Future<void> run(String script) async {
    for (final tok in script.split(RegExp(r'\s+')).where((s) => s.isNotEmpty)) {
      final k = tok[0];
      final n = int.tryParse(tok.substring(1)) ?? 1;
      switch (k) {
        case 'f':
          for (var i = 0; i < n; i++) {
            await step();
          }
        case 'z':
          ok();
          holdOk = true;
          await step();
          holdOk = false;
        case 'x':
          cancel();
          holdCancel = true;
          await step();
          holdCancel = false;
        case 'X':
          holdCancel = true;
          r.press(cancel: true);
          for (var i = 0; i < n; i++) {
            await step();
          }
          holdCancel = false;
        case 'L' || 'R' || 'U' || 'D':
          holdDir = const {'L': 4, 'R': 6, 'U': 8, 'D': 2}[k]!;
          r.press(dir: holdDir);
          for (var i = 0; i < n; i++) {
            await step();
          }
          holdDir = 0;
        case 'M':
          for (var i = 0; i < n; i++) {
            await step();
            if ((r.message != null || r.choices != null) && i % 8 == 0) {
              if (r.choices != null) {
                r.choose(r.choiceIdx);
              } else {
                r.closeMessage();
              }
            }
          }
        case 'c':
          if (r.choices != null) r.choose(n);
          await step();
        case 's':
          snapshot();
      }
    }
    snapshot();
  }
}

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln('使い方: dart run tool/sim.dart <Dataフォルダ> "<操作>"');
    exit(1);
  }
  final s = Sim();
  await s.load(args[0]);
  await s.run(args.length > 1 ? args[1] : 'M600');
  exit(0);
}
