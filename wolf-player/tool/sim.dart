import 'dart:math' as math;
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
//   g10,7 その場所まで歩く（道を探して1歩ずつ。途中で文章が出たら送る）
//   e     いまのマップのイベント一覧を出す
//   S2100089=5  変数を書き換える（場面を飛ばして先を試すとき）
//   W11,30,14   マップ11の(30,14)へ移動する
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
  String curMapFile = '';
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
    if (field == 8 && who != -1) return a == null ? -1 : r.shadowOf(who);
    // 11 = 今のページ番号（1〜、無ければ 0）。敵のAIが「まだいるか」を見るのに使う
    if (field == 11 && who != -1) return a == null ? 0 : math.max(0, r.pageNo(who));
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
      if (TileSet.isEmpty(v) || v == 0) continue;
      final f = t.flagOf(v);
      // カウンター（0x100）は下のレイヤーで決まる。本物では天板の上を歩ける（店のカウンターの角が出口）
      if ((f & 0x210) != 0) continue;
      return (f & 0x0F) == 0x0F;
    }
    return false;
  }

  /// カウンター属性（0x100）のマスか。目の前がカウンターならその向こうも調べられる
  bool _isCounter(int x, int y) {
    final m = map, t = ts;
    if (m == null || t == null || m.tiles == null) return false;
    if (x < 0 || y < 0 || x >= m.width || y >= m.height) return false;
    for (var l = m.layers - 1; l >= 0; l--) {
      final v = m.tile(l, x, y);
      if (TileSet.isEmpty(v)) continue;
      if ((t.flagOf(v) & 0x100) != 0) return true;
    }
    return false;
  }

  bool _blocked(int x, int y) {
    final m = map;
    if (m == null) return true;
    if (_tileBlocked(x, y)) return true;
    for (final e in m.events) {
      final a = r.actors[e.id];
      if (a == null || a.through || r.erased.contains(e.id)) continue;
      final p = r.pageOf(e);
      if (!WolfRuntime.covers(a, p, x, y)) continue;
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
    curMapFile = f;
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
    final spots = [(h.x, h.y), (fx, fy)];
    if (_isCounter(fx, fy)) spots.add((fx * 2 - h.x, fy * 2 - h.y));
    for (final (x, y) in spots) {
      for (final e in m.events) {
        final a = r.actors[e.id];
        if (a == null || r.erased.contains(e.id)) continue;
        final p = r.pageOf(e);
        if (!WolfRuntime.covers(a, p, x, y)) continue;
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
      if (a == null || r.erased.contains(e.id)) continue;
      final p = r.pageOf(e);
      if (!WolfRuntime.covers(a, p, x, y)) continue;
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
    if (map != null && !h.moving && h.route == null && holdDir != 0 && (!r.busy || (r.heroCanMove && r.message == null && r.choices == null))) {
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
    if (r.heroLanded && !r.busy && r.hero.route == null && !r.hero.moving) {
      // 坂の階段のように、イベントで動かされて乗ったマスも触れたことにする
      r.heroLanded = false;
      touch(r.hero.x, r.hero.y);
    }
    r.tilesChanged = false;
    final tr = r.tilesetReq;
    if (tr != null) {
      r.tilesetReq = null;
      if (tr >= 0 && tr < tilesets.length) ts = tilesets[tr];
      out('タイルセット → $tr');
    }
    final pm = r.pendingMap;
    if (pm != null) {
      out('場所移動 → マップ${pm.$1} (${pm.$2},${pm.$3})${r.status}');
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

  void events() {
    final m = map;
    if (m == null) return;
    for (final e in m.events) {
      final p = r.pageOf(e);
      final a = r.actors[e.id];
      if (p == null || a == null) continue;
      out('   ev${e.id} ${e.name} (${a.x},${a.y}) 起動${p.trigger} 命令${p.cmds.length} g=${a.graphic ?? p.graphic}');
    }
  }

  /// 道を探して (tx,ty) まで歩く。着いたら（または隣で）止まる
  /// イベント ev に向かって歩く。メッセージ・処理が始まったら止まる（戦闘の確認用）
  Future<void> chase(int ev) async {
    for (var guard = 0; guard < 3000; guard++) {
      if (r.message != null || r.choices != null) {
        out('追跡: メッセージが出た（EV$ev）');
        return;
      }
      final a = r.actors[ev];
      if (a == null || r.erased.contains(ev)) {
        out('追跡: EV$ev がいない');
        return;
      }
      final h = r.hero;
      if (h.moving) {
        await step();
        continue;
      }
      if ((h.x - a.x).abs() + (h.y - a.y).abs() == 1) {
        out('追跡: EV$ev の隣（${h.x},${h.y}）');
        holdDir = a.x > h.x ? 6 : a.x < h.x ? 4 : a.y > h.y ? 2 : 8;
        await step();
        holdDir = 0;
        return;
      }
      final d = _nextDir(h.x, h.y, a.x, a.y);
      if (d == 0) {
        await step();
        continue;
      }
      holdDir = d;
      await step();
      holdDir = 0;
    }
    out('追跡: 時間切れ');
  }

  Future<void> walkTo(int tx, int ty) async {
    for (var guard = 0; guard < 4000; guard++) {
      if (r.message != null || r.choices != null) {
        await step();
        if (guard % 8 == 0) {
          if (r.choices != null) {
            r.choose(r.choiceIdx);
          } else {
            r.closeMessage();
          }
        }
        continue;
      }
      final h = r.hero;
      if (h.x == tx && h.y == ty) break;
      if (h.moving || r.busy) {
        await step();
        continue;
      }
      final d = _nextDir(h.x, h.y, tx, ty);
      if (d == 0) {
        out('!! ($tx,$ty) への道が見つからない（いま ${h.x},${h.y}）');
        break;
      }
      holdDir = d;
      await step();
      holdDir = 0;
    }
    holdDir = 0;
  }

  int _nextDir(int sx, int sy, int tx, int ty) {
    final m = map;
    if (m == null) return 0;
    final w = m.width, hgt = m.height;
    final prev = List<int>.filled(w * hgt, -1);
    final q = <int>[ty * w + tx];
    prev[ty * w + tx] = ty * w + tx;
    for (var qi = 0; qi < q.length; qi++) {
      final c = q[qi], x = c % w, y = c ~/ w;
      for (final (dx, dy) in const [(0, 1), (-1, 0), (1, 0), (0, -1)]) {
        final nx = x + dx, ny = y + dy;
        if (nx < 0 || ny < 0 || nx >= w || ny >= hgt) continue;
        final k = ny * w + nx;
        if (prev[k] >= 0) continue;
        if (nx == sx && ny == sy) {
          return dx == 1 ? 4 : dx == -1 ? 6 : dy == 1 ? 8 : 2;
        }
        if (_blocked(nx, ny)) continue;
        prev[k] = c;
        q.add(k);
      }
    }
    return 0;
  }

  /// 画面の材料を JSON に書き出す（/tmp/pics.json）。Python で絵にして本物と比べる
  void dumpPics() {
    final ks = r.pics.keys.toList()..sort();
    final h = r.hero;
    final j = {
      'frame': r.frameNo,
      'map': r.mapId,
      'mapFile': curMapFile,
      'hero': [h.x, h.y, h.dir],
      'message': r.message,
      'choices': r.choices,
      'choiceIdx': r.choiceIdx,
      'msgX': r.vars[9000001], 'msgY': r.vars[9000002],
      'pics': [
        for (final k in ks)
          {
            'id': k, 'file': r.pics[k]!.file, 'type': r.pics[k]!.type, 'text': r.pics[k]!.text,
            'x': r.pics[k]!.x, 'y': r.pics[k]!.y, 'op': r.pics[k]!.opacity, 'zoom': r.pics[k]!.zoom,
            'anchor': r.pics[k]!.anchor, 'blend': r.pics[k]!.blend, 'divW': r.pics[k]!.divW, 'divH': r.pics[k]!.divH,
            'pattern': r.pics[k]!.pattern, 'sx': r.pics[k]!.shiftX, 'sy': r.pics[k]!.shiftY,
          }
      ],
    };
    File('/tmp/pics.json').writeAsStringSync(jsonEncode(j));
    out('ピクチャを /tmp/pics.json に書き出し（${ks.length}枚）');
  }

  void snapshot() {
    final h = r.hero;
    out('-- 様子: マップ${r.mapId} 主人公(${h.x},${h.y}) 向き${h.dir} busy=${r.busy}${r.status}');
    out('   主人公の絵: g=${h.graphic} hg=${r.heroGraphic} s9900010=${r.strs[9900010]} op=${h.opacity}');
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
        case 'Y':
          // サブキー（C キー）
          r.press(sub: true);
          r.heldSub = true;
          await step();
          r.heldSub = false;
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
        case 'Z':
          // Z<種>: 乱数の種を決める（ランダムダンジョンを毎回同じにする）
          r.rnd = math.Random(n);
        case 'Q':
          // Q<map>: そのマップに移るまで進める（メッセージは送る）。戦闘など長さが変わる場面の後に使う
          for (var i = 0; i < 40000 && r.mapId != n; i++) {
            await step();
            if ((r.message != null || r.choices != null) && i % 8 == 0) {
              if (r.choices != null) {
                r.choose(r.choiceIdx);
              } else {
                r.closeMessage();
              }
            }
          }
          out('Q: マップ${r.mapId}');
        case 'c':
          if (r.choices != null) r.choose(n);
          await step();
        case 's':
          snapshot();
        case 'P':
          dumpPics();
        case 'V':
          out('V$n = ${r.get(n, null)}');
        case 'B':
          final m = map;
          if (m != null) {
            for (var y = 0; y < m.height; y++) {
              out('   ${[for (var x = 0; x < m.width; x++) x == r.hero.x && y == r.hero.y ? '@' : _tileBlocked(x, y) ? '#' : _blocked(x, y) ? 'e' : '.'].join()}');
            }
          }
        case 'K':
          // K<y0>,<y1>: 各レイヤーのチップ番号（x 0..19）
          final kk = tok.substring(1).split(',').map(int.parse).toList();
          final m = map;
          if (m != null) {
            for (var l = 0; l < m.layers; l++) {
              for (var y = kk[0]; y <= kk[1] && y < m.height; y++) {
                out('L$l y$y ${[for (var x = 0; x < 20 && x < m.width; x++) m.tile(l, x, y)].join(' ')}');
              }
            }
          }
        case 'T':
          // T152 または T152,50000（追う行数）
          final tp = tok.substring(1).split(',');
          r.traceCe = int.parse(tp[0]);
          r.traceLeft = tp.length > 1 ? int.parse(tp[1]) : 4000;
          r.onTrace = (x) => out(x);
        case 'e':
          events();
        case 'S':
          final kv = tok.substring(1).split('=');
          r.set(int.parse(kv[0]), int.parse(kv[1]), null);
          out('${kv[0]} ← ${kv[1]}');
        case 'C':
          // C<ce>,<数値1>,... : メインのスレッドでコモンイベントを呼ぶ
          final w = tok.substring(1).split(',').map(int.parse).toList();
          r.callCommon(r.main, w[0], w.sublist(1), const [], -1);
          out('コモン ${w[0]} 呼出 ${w.sublist(1)}');
          await step();
        case 'W':
          final w = tok.substring(1).split(',').map(int.parse).toList();
          r.pendingMap = (w[0], w[1], w[2]);
          await step();
        case 'H':
          await chase(n);
        case 'g':
          final xy = tok.substring(1).split(',');
          await walkTo(int.parse(xy[0]), int.parse(xy[1]));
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
