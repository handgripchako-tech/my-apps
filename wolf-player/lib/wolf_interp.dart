// ウディタのイベント実行（イベントコマンドの解釈）。
// 命令の形式は wolfrpg-map-parser（MIT）と実データの確認から。
// 画面に関わること（マップ読み込み・ファイル読み込み・描画）は WolfHost を通して外に任せる。
import 'dart:math' as math;

import 'wolf_data.dart';

/// 実行側が外（画面）に頼むこと
abstract class WolfHost {
  /// テキストファイルを読む（無ければ null）
  Future<String?> readText(String path);
  /// 主人公の情報（0 X / 1 Y / 5 向き など）。who: -1 主人公、0以上 マップイベント
  int charInfo(int who, int field);
  /// タイルの通行判定（キャラは見ない）
  bool tilePassable(int x, int y);
  /// キャラクター画像の番号 → ファイル名
  String charGraphic(int n);
  /// 音を鳴らす（kind 0 BGM / 1 BGS / 2 SE、file が空なら止める）
  void playSound(int kind, String file, int volume, int tempo, int loopMs);
  /// セーブなど、残しておくデータが変わった（画面側がまとめて保存する）
  void storeChanged();
  /// マップの幅・高さ
  int get mapWidth;
  int get mapHeight;
}

int _cmp(int a, int b, int op) {
  switch (op) {
    case 0:
      return a > b ? 1 : 0;
    case 1:
      return a >= b ? 1 : 0;
    case 2:
      return a == b ? 1 : 0;
    case 3:
      return a <= b ? 1 : 0;
    case 4:
      return a < b ? 1 : 0;
    case 5:
      return a != b ? 1 : 0;
    case 6:
      return (a & b) != 0 ? 1 : 0;
  }
  return 0;
}

bool compare(int a, int b, int op) => _cmp(a, b, op) == 1;

class WFrame {
  final List<Cmd> cmds;
  int pc = 0;
  final int evid; // マップイベント番号（-1 なし）
  final int ceid; // コモンイベント番号（-1 なし）
  final Map<int, int> loops = {};
  int retVar = -1, retIdx = -1;
  WFrame(this.cmds, {this.evid = -1, this.ceid = -1});
}

/// 1本の実行の流れ（メイン、並列イベントごと）
class WThread {
  final List<WFrame> frames = [];
  int wait = 0;
  /// 待っているもの: null / 'msg' / 'choice' / 'key' / 'io' / 'map'
  String? waiting;
  // キー待ち
  int keyVar = -1, keyWord = 0;
  // 選択肢
  int choiceAt = -1;
  WActor? moveWho;
  final int evid;
  final int ceid;
  WThread({this.evid = -1, this.ceid = -1});
  bool get idle => frames.isEmpty && wait == 0 && waiting == null;
}

class WPic {
  String file;
  int type; // 0 画像 / 0x10 文字列変数のファイル / 0x20 文字列 / 0x30 ウィンドウ
  String text = '';
  double x, y, opacity, zoom;
  int anchor, blend, divW, divH, pattern;
  // 動き（移動中）
  double fx = 0, fy = 0, fo = 0, fz = 0, tx = 0, ty = 0, to = 0, tz = 0;
  int moveLeft = 0, moveTotal = 0;
  bool erasing = false;
  // エフェクト: 自動パターン切り替え（1 一回 / 2 ループ / 3 往復）
  int autoMode = 0, autoFrom = 1, autoTo = 1, autoWait = 1, autoCount = 0, autoStep = 1;
  // 描画位置のずれ・シェイク
  double shiftX = 0, shiftY = 0;
  int shakeLeft = 0, shakePow = 0;
  WPic(this.file, this.type, this.x, this.y, this.opacity, this.zoom, this.anchor, this.blend, this.divW, this.divH, this.pattern);
  WPic copy() => WPic(file, type, x, y, opacity, zoom, anchor, blend, divW, divH, pattern)
    ..text = text
    ..fx = fx
    ..fy = fy
    ..fo = fo
    ..fz = fz
    ..tx = tx
    ..ty = ty
    ..to = to
    ..tz = tz
    ..moveLeft = moveLeft
    ..moveTotal = moveTotal
    ..autoMode = autoMode
    ..autoFrom = autoFrom
    ..autoTo = autoTo
    ..autoWait = autoWait;
}

/// マップ上のキャラ（主人公・イベント）
class WActor {
  final int id; // -1 主人公
  int x, y, dir;
  double ox = 0, oy = 0; // 移動中の残り（タイル単位、0 に向かって減る）
  double step = 0.125; // 1フレームで進む量（タイル）
  int anim = 0, animCount = 0;
  int walkT = 0; // 歩き終わってからしばらく歩きの絵を続ける（1歩ごとのちらつき防止）
  bool get walking => moving || walkT > 0;
  String? graphic; // 移動ルートで変えたとき
  double opacity = 255;
  int speed = 3;
  bool through = false, fixedDir = false;
  int pattern = -1;
  List<RouteCmd>? route;
  int ri = 0, rwait = 0, blockedFor = 0;
  bool repeat = false, skip = false;
  bool arrived = false;
  // ページに設定された「いつもの動き」
  EvPage? curPage;
  bool autoRoute = false; // いま動いているルートがページのもの（イベント命令の「動作完了待ち」に含めない）
  bool autoDone = false; // 繰り返さないページルートは1回で終わり
  int autoWait = 0;
  WActor(this.id, this.x, this.y, this.dir);
  bool get moving => ox != 0 || oy != 0;
  bool get busy => moving || route != null;
}

class WolfRuntime {
  final WolfHost host;
  final WolfDb udb, cdb, sdb;
  final List<CommonEvent> commons;
  final Map<String, int> commonByName = {};
  WolfRuntime(this.host, this.udb, this.cdb, this.sdb, this.commons) {
    for (final db in [udb, cdb, sdb]) {
      for (final ty in db.types) {
        ty.keepOriginal();
      }
    }
    for (final c in commons) {
      commonByName.putIfAbsent(c.name, () => c.id);
    }
    vars.addAll({9000115: 330, 9000116: 640, 9000117: 480, 9000118: 16, 9000111: 1, 9000000: -1, 9000012: 0});
    // ゲームが「文章表示中？」(9000012) を見て自分で枠を描く作りか（悠遠物語の文章表示処理など）
    customMsg = commons.any((c) =>
        (c.trigger == 2 || c.trigger == 3) && c.cmds.any((m) => m.code == 111 && m.args.length > 1 && m.args[1] == 9000012));
  }

  /// 241 で切り替えるタイルセット（main が読み直したら null に戻す）
  int? tilesetReq;

  /// 文章の枠をゲーム側が描く（プレーヤーは文字だけ描く）
  bool customMsg = false;

  /// 文章を出す。先頭の「@数字」は顔グラフィック番号（システム変数0）
  void _showMessage(String text) {
    // 「@数字」が無い文章は、前の顔番号のまま（本物もそう表示される）
    var body = text;
    final m = RegExp(r'^@(-?\d+)\n?').firstMatch(text);
    if (m != null) {
      vars[9000000] = int.parse(m.group(1)!);
      body = text.substring(m.end);
    }
    strs[9900025] = body; // [読]文章表示の内容
    // ゲームが足す先頭・最後尾（スキップの \> やオートの \.\^ など）
    final full = (strs[9900026] ?? '') + body + (strs[9900027] ?? '');
    vars[9000012] = 1;
    message = full;
    // 「\^」は表示が終わったら自動で閉じる。「\.」は1/4秒、「\|」は1秒待つ
    if (full.contains('\\^')) {
      final n = plainText(full).replaceAll('\n', '').length;
      final speed = (vars[9000009] ?? 0) > 0 ? vars[9000009]! : 0;
      msgAuto = (speed > 0 ? n * 60 ~/ speed : 0) +
          15 * '\\.'.allMatches(full).length +
          60 * '\\|'.allMatches(full).length +
          1;
    } else {
      msgAuto = 0;
    }
  }

  /// 自動で閉じるまでのフレーム数（0 は自動で閉じない）
  int msgAuto = 0;

  void _endMessage() {
    message = null;
    msgAuto = 0;
    vars[9000012] = 0;
  }

  math.Random rnd = math.Random();
  final Map<int, int> vars = {};
  final Map<int, String> strs = {};
  final Map<String, int> mself = {}; // "map:ev:n"
  final Map<int, Object> cself = {}; // ce*100+n
  final Map<String, String> files = {}; // 書き出したファイル・読み込んだファイル
  final Set<String> reading = {};
  final Map<String, Map<int, Object>> saves = {}; // 変数の保存先（ファイル名ごと）
  final Map<int, WPic> pics = {};
  final List<String> log = [];
  void _note(String s) {
    log.add(s);
    if (log.length > 300) log.removeAt(0);
  }

  int mapId = -1;
  WolfMap? map;
  final WActor hero = WActor(-1, 0, 0, 2);
  bool tilesChanged = false;
  final Map<int, WActor> actors = {};
  final Set<int> erased = {};

  // メッセージ・選択肢（画面が表示する）
  String? message;
  List<String>? choices;
  int choiceCancel = -1;
  int choiceIdx = 0;

  // 画面のシェイク・スクロール（画面側が描くときに足す）
  double shakeX = 0, shakeY = 0;
  int shakeLeft = 0, shakePower = 0, shakeSpeed = 0;
  bool shakeHoriz = false;
  double scrollX = 0, scrollY = 0, scrollTX = 0, scrollTY = 0, scrollSpeed = 4;
  bool get scrolling => scrollX != scrollTX || scrollY != scrollTY;
  // イベント中でも主人公を動かせる（230/231）
  bool heroFree = false;
  /// 移動許可中でも、キー入力待ちの間（メニュー操作など）は歩かせない
  /// キー入力待ち（メニュー）が方向キーを受け取ったら、離すまで主人公は歩かせない（メニューのカーソル操作で歩いてしまう）
  bool dirEaten = false;
  bool get heroCanMove => heroFree && main.waiting != 'key' && !dirEaten;
  // 予約されたコモン（211）
  final List<int> reserved = [];

  // 画面の色（%）と変化
  double tone = 100, toneFrom = 100, toneTo = 100;
  // 画面の切り替え（161 で今の画面を止め、162 で新しい画面へ溶かす）
  bool freezeReq = false;
  int transTime = 20, transT = 0, transLen = 0;
  /// 止めた画面の濃さ（1 で止めた画面だけ、0 で新しい画面だけ）
  double get freezeAlpha => !freezeReq ? 0 : (transLen <= 0 ? 1 : (1 - transT / transLen).clamp(0.0, 1.0));
  int toneLeft = 0, toneTotal = 0;

  // 主人公のグラフィック（パーティの1人目）
  String heroGraphic = '';
  bool heroGraphicSet = false;

  // マップ移動の依頼（画面が読み込み後に mapLoaded を呼ぶ）
  (int, int, int)? pendingMap;
  bool ended = false;
  bool toTitle = false;

  final WThread main = WThread();
  final List<WThread> mapThreads = [];
  final Map<int, WThread> commonThreads = {};

  // キー入力（画面から）
  int heldDir = 0; // 2/4/6/8
  bool heldOk = false, heldCancel = false, heldSub = false;
  bool _okEdge = false, _cancelEdge = false, _subEdge = false;
  int _dirEdge = 0;
  // ゲーム独自のキー（キーコンフィグの枠: 0 決定 1 キャンセル 2 サブ 3 メニュー 4 タブ← 5 タブ→
  // 6 タブ決定 7 スキップ 8 超必殺 9 説明・地図 10,11 予備）
  final Set<int> heldSlots = {};
  static const _kbDefault = [144, 145, 146, 147, 130, 131, 129, 132, 133, 115, 118, 119];
  static const _padDefault = [303, 301, 302, 304, 305, 307, 306, 308, 310, 309, 311, 312];
  List<int> _heldSlotList() => [if (heldOk) 0, if (heldCancel) 1, if (heldSub) 2, ...heldSlots];
  int _slotCode(int slot, bool pad) {
    final v = vars[(pad ? 2900020 : 2900032) + slot];
    if (v != null && v != 0) return v;
    return (pad ? _padDefault : _kbDefault)[slot];
  }

  void press({int dir = 0, bool ok = false, bool cancel = false, bool sub = false}) {
    if (dir != 0) _dirEdge = dir;
    if (ok) _okEdge = true;
    if (cancel) _cancelEdge = true;
    if (sub) _subEdge = true;
  }

  // ------------------------------------------------------------------
  // DB
  WolfDb _dbKind(int k) => k == 0 ? cdb : (k == 1 ? sdb : udb);

  Object? dbGet(WolfDb db, int t, int d, int f) {
    if (t < 0 || t >= db.types.length) return null;
    return db.types[t].getAt(d, f);
  }

  void dbSet(WolfDb db, int t, int d, int f, Object v) {
    if (t < 0 || t >= db.types.length) return;
    db.types[t].setAt(d, f, v);
  }

  (WolfDb, int, int, int) dbRef(int v) {
    v -= 1000000000;
    final kind = v ~/ 100000000;
    v %= 100000000;
    final db = kind == 1 ? cdb : (kind == 3 ? sdb : udb);
    return (db, v ~/ 1000000, (v ~/ 100) % 10000, v % 100);
  }

  // ------------------------------------------------------------------
  // 変数
  int _toInt(Object? x) => x is int ? x : (int.tryParse('${x ?? ''}'.trim()) ?? 0);

  String _mk(int ev, int n) => '$mapId:$ev:$n';

  bool isStr(int v) {
    if (v >= 3000000 && v < 4000000) return true;
    if (v >= 9900000 && v < 10000000) return true;
    if (v >= 1600005 && v <= 1600009) return true;
    if (v >= 15000000 && v < 16000000 && v % 100 >= 5 && v % 100 <= 9) return true;
    if (v >= 1000000000) {
      final (db, t, d, f) = dbRef(v);
      return t >= 0 && t < db.types.length && db.types[t].isStrField(f);
    }
    return false;
  }

  int get(int v, WFrame? fr) {
    if (v < 1000000) return v;
    if (v >= 1000000000) {
      final (db, t, d, f) = dbRef(v);
      return _toInt(dbGet(db, t, d, f));
    }
    if (v >= 1000000 && v < 1100000) return mself[_mk((v - 1000000) ~/ 10, v % 10)] ?? 0;
    if (v >= 1100000 && v < 1100010) return mself[_mk(fr?.evid ?? -1, v - 1100000)] ?? 0;
    if (v >= 1600000 && v < 1600100) return _toInt(cself[(fr?.ceid ?? -1) * 100 + v - 1600000]);
    if (v >= 15000000 && v < 16000000) return _toInt(cself[v - 15000000]);
    if (v >= 8000000 && v < 9000000) return rnd.nextInt(v - 8000000 + 1);
    if (isStr(v)) return _toInt(strs[v]);
    if (v >= 9100000 && v < 9180000) return host.charInfo((v - 9100000) ~/ 10, v % 10);
    if (v >= 9180000 && v < 9190000) return (v - 9180000) < 10 ? host.charInfo(-1, v - 9180000) : 0;
    if (v >= 9190000 && v < 9200000) return host.charInfo(fr?.evid ?? -1, v - 9190000);
    return vars[v] ?? 0;
  }

  void set(int v, int x, WFrame? fr) {
    if (v >= 1000000000) {
      final (db, t, d, f) = dbRef(v);
      dbSet(db, t, d, f, x);
      return;
    }
    if (v >= 1000000 && v < 1100000) {
      mself[_mk((v - 1000000) ~/ 10, v % 10)] = x;
      return;
    }
    if (v >= 1100000 && v < 1100010) {
      mself[_mk(fr?.evid ?? -1, v - 1100000)] = x;
      return;
    }
    if (v >= 1600000 && v < 1600100) {
      cself[(fr?.ceid ?? -1) * 100 + v - 1600000] = x;
      return;
    }
    if (v >= 15000000 && v < 16000000) {
      cself[v - 15000000] = x;
      return;
    }
    if (isStr(v)) {
      strs[v] = '$x';
      return;
    }
    vars[v] = x;
  }

  String gets(int v, WFrame? fr) {
    if ((v >= 3000000 && v < 4000000) || (v >= 9900000 && v < 10000000)) return strs[v] ?? '';
    if (v >= 1600000 && v < 1600100) return '${cself[(fr?.ceid ?? -1) * 100 + v - 1600000] ?? ''}';
    if (v >= 15000000 && v < 16000000) return '${cself[v - 15000000] ?? ''}';
    if (v >= 1000000000) {
      final (db, t, d, f) = dbRef(v);
      return '${dbGet(db, t, d, f) ?? ''}';
    }
    return '${get(v, fr)}';
  }

  void sets(int v, String x, WFrame? fr) {
    if (v >= 1600000 && v < 1600100) {
      cself[(fr?.ceid ?? -1) * 100 + v - 1600000] = x;
      return;
    }
    if (v >= 15000000 && v < 16000000) {
      cself[v - 15000000] = x;
      return;
    }
    if (v >= 1000000000) {
      final (db, t, d, f) = dbRef(v);
      dbSet(db, t, d, f, x);
      return;
    }
    strs[v] = x;
  }

  static final _esc = RegExp(r'\\(s|v|self|cself|sysS|sys|udb|cdb|sdb|v\d)\[([0-9:\-]+)\]');

  /// 文字列中の \s[n] などを中身に置き換える
  String expand(String t, WFrame? fr) {
    for (var k = 0; k < 4; k++) {
      final t2 = t.replaceAllMapped(_esc, (m) {
        final key = m.group(1)!, n = m.group(2)!;
        final i = int.tryParse(n) ?? 0;
        switch (key) {
          case 's':
            return strs[3000000 + i] ?? '';
          case 'v':
            return '${vars[2000000 + i] ?? 0}';
          case 'self':
            return '${get(1100000 + i, fr)}';
          case 'cself':
            return '${cself[(fr?.ceid ?? -1) * 100 + i] ?? 0}';
          case 'sys':
            return '${vars[9000000 + i] ?? 0}';
          case 'sysS':
            return strs[9900000 + i] ?? '';
          case 'udb':
          case 'cdb':
          case 'sdb':
            final a = n.split(':').map((e) => int.tryParse(e) ?? 0).toList();
            if (a.length < 3) return '';
            final db = key == 'udb' ? udb : (key == 'cdb' ? cdb : sdb);
            return '${dbGet(db, a[0], a[1], a[2]) ?? ''}';
        }
        if (key.length == 2 && key[0] == 'v') {
          final k2 = int.parse(key[1]);
          return '${vars[2000000 + k2 * 100000 + i] ?? 0}';
        }
        return m.group(0)!;
      });
      if (t2 == t) break;
      t = t2;
    }
    return t;
  }

  // ------------------------------------------------------------------
  // マップ
  void setMap(int id, WolfMap m) {
    tr('マップ $id');
    mapId = id;
    map = m;
    erased.clear();
    mapThreads
      ..clear()
      ..addAll([for (final e in m.events) WThread(evid: e.id)]);
    actors.clear();
    for (final e in m.events) {
      final p = pageOf(e) ?? (e.pages.isEmpty ? null : e.pages.first);
      actors[e.id] = WActor(e.id, e.x, e.y, _dir8(p?.dir ?? 2));
    }
    hero.route = null;
    hero.ox = hero.oy = 0;
    scrollX = scrollY = scrollTX = scrollTY = 0;
    // マップのBGM・BGS（システムDB マップ設定）
    if (sdb.types.isNotEmpty) {
      final ms = sdb.types[0];
      for (final kind in [0, 1]) {
        final n = ms.intAt(id, 1 + kind);
        if (n == -3) {
          final f = ms.strAt(id, 5 + kind);
          if (f.isNotEmpty) host.playSound(kind, f, 100, 100, 0);
        } else if (n >= 0) {
          soundEntry(kind, n);
        }
      }
    }
  }

  /// システムDBの BGM/BGS/SE リストの番号で鳴らす（0 や空は止める）
  void soundEntry(int kind, int n) {
    final ty = kind + 1;
    if (sdb.types.length <= ty) return;
    final t = sdb.types[ty];
    if (n < 0 || n >= t.count) {
      if (kind != 2) host.playSound(kind, '', 100, 100, 0);
      return;
    }
    final f = t.strAt(n, 0);
    if (f.isEmpty) {
      if (kind != 2) host.playSound(kind, '', 100, 100, 0);
      return;
    }
    host.playSound(kind, f, t.intAt(n, 1), t.intAt(n, 2), kind == 2 ? 0 : t.intAt(n, 3));
  }

  static int _dir8(int d) => (d >= 1 && d <= 9) ? d : 2;

  WActor? actorOf(int who, WFrame? fr) {
    if (who == -1) return hero;
    if (who == -2) who = fr?.evid ?? -1;
    if (who >= 1000000) who = get(who, fr);
    if (who == -1) return hero;
    return actors[who];
  }

  /// イベントの当たり判定（接触範囲拡張で横・縦に広がる）
  static bool covers(WActor a, EvPage? p, int x, int y) {
    final w = p?.colW ?? 0, h = p?.colH ?? 0;
    return (x - a.x).abs() <= w && (y - a.y).abs() <= h;
  }

  bool _canGo(WActor a, int nx, int ny) {
    final m = map;
    if (m == null || nx < 0 || ny < 0 || nx >= m.width || ny >= m.height) return false;
    if (a.through) return true;
    if (!host.tilePassable(nx, ny)) return false;
    if (a.id != -1 && hero.x == nx && hero.y == ny) return false;
    for (final o in actors.values) {
      if (identical(o, a) || o.through || erased.contains(o.id) || o.x != nx || o.y != ny) continue;
      final e = m.events.where((e) => e.id == o.id).firstOrNull;
      final p = e == null ? null : pageOf(e);
      if (p != null && p.graphic.isNotEmpty) return false;
    }
    return true;
  }

  static const _dx = {1: -1, 2: 0, 3: 1, 4: -1, 6: 1, 7: -1, 8: 0, 9: 1};
  static const _dy = {1: 1, 2: 1, 3: 1, 4: 0, 6: 0, 7: -1, 8: -1, 9: -1};

  /// 1マス進む（できなければ false）
  bool stepActor(WActor a, int d, {bool turn = true}) {
    if (turn && !a.fixedDir) a.dir = d == 1 || d == 7 ? 4 : (d == 3 || d == 9 ? 6 : d);
    final nx = a.x + (_dx[d] ?? 0), ny = a.y + (_dy[d] ?? 0);
    if (!_canGo(a, nx, ny)) return false;
    a.x = nx;
    a.y = ny;
    a.ox = -(_dx[d] ?? 0).toDouble();
    a.oy = -(_dy[d] ?? 0).toDouble();
    return true;
  }

  MapEvent? _evById(int id) {
    final m = map;
    if (m == null) return null;
    for (final e in m.events) {
      if (e.id == id) return e;
    }
    return null;
  }

  int _speedFrames(int sp) => const [64, 32, 24, 16, 8, 4, 2][sp.clamp(0, 6)];

  /// 主人公が1マス進み終えた（動作指定で動かされた分も含む）。イベント中なら終わってから触れた判定をする
  bool heroLanded = false;

  void _updateActors() {
    for (final a in [hero, ...actors.values]) {
      a.arrived = false;
      if (a.moving) {
        final st = a.route != null || a.id != -1 ? 1 / _speedFrames(a.speed) : a.step;
        a.ox = a.ox > 0 ? math.max(0.0, a.ox - st) : math.min(0.0, a.ox + st);
        a.oy = a.oy > 0 ? math.max(0.0, a.oy - st) : math.min(0.0, a.oy + st);
        if (++a.animCount % 8 == 0) a.anim = (a.anim + 1) % 4;
        a.walkT = 3;
        if (!a.moving) {
          a.arrived = true;
          if (identical(a, hero)) heroLanded = true;
        }
        continue;
      }
      if (a.walkT > 0) a.walkT--;
      if (a.id >= 0) {
        final e = _evById(a.id);
        if (e != null) _autoMove(a, e);
      }
      if (a.route == null) {
        continue;
      }
      if (a.rwait > 0) {
        a.rwait--;
        continue;
      }
      _routeStep(a);
    }
  }

  void _routeStep(WActor a) {
    final r = a.route!;
    if (a.ri >= r.length) {
      if (a.repeat && r.isNotEmpty) {
        a.ri = 0;
      } else {
        a.route = null;
        a.autoRoute = false;
        return;
      }
    }
    final c = r[a.ri];
    var done = true;
    int arg(int k) {
      final v = k < c.args.length ? c.args[k] : 0;
      // ページの動作ルートに変数が書かれている場合は、そのイベントの値として読む
      if (v >= 1000000 && v < 10000000) return get(v, WFrame(const [], evid: a.id));
      return v;
    }
    switch (c.id) {
      case 0:
      case 1:
      case 2:
      case 3:
      case 4:
      case 5:
      case 6:
      case 7:
        const ds = [2, 4, 6, 8, 1, 3, 7, 9];
        done = stepActor(a, ds[c.id]);
      case 8:
      case 9:
      case 10:
      case 11:
        a.dir = const [2, 4, 6, 8][c.id - 8];
      case 12:
      case 13:
      case 14:
      case 15:
        a.dir = const [1, 3, 7, 9][c.id - 12];
      case 16:
        done = stepActor(a, const [2, 4, 6, 8][rnd.nextInt(4)]) || true;
      case 17:
      case 18:
        final dx = hero.x - a.x, dy = hero.y - a.y;
        int d = dx.abs() > dy.abs() ? (dx > 0 ? 6 : 4) : (dy > 0 ? 2 : 8);
        if (c.id == 18) d = 10 - d;
        done = stepActor(a, d);
      case 19:
        done = stepActor(a, a.dir);
      case 20:
        done = stepActor(a, 10 - a.dir, turn: false);
      case 22:
        a.dir = const {2: 4, 4: 8, 8: 6, 6: 2}[a.dir] ?? 2;
      case 23:
        a.dir = const {2: 6, 6: 8, 8: 4, 4: 2}[a.dir] ?? 2;
      case 24:
      case 25:
        a.dir = const [2, 4, 6, 8][rnd.nextInt(4)];
      case 26:
      case 27:
        final dx = hero.x - a.x, dy = hero.y - a.y;
        int d = dx.abs() > dy.abs() ? (dx > 0 ? 6 : 4) : (dy > 0 ? 2 : 8);
        a.dir = c.id == 27 ? 10 - d : d;
      case 28:
        // 変数操作: 動いているキャラの立場で 変数[args0] = args1
        if (c.args.isNotEmpty) {
          final f = WFrame(const [], evid: a.id);
          set(c.args[0], c.args.length > 1 ? arg(1) : 0, f);
        }
      case 53:
        // 指定イベント（変数で指定）へ近づく
        final who = arg(0);
        final o = who == -1 || who == -2 ? hero : actors[who];
        if (o != null && !identical(o, a)) {
          final dx = o.x - a.x, dy = o.y - a.y;
          if (dx != 0 || dy != 0) {
            final d = dx.abs() > dy.abs() ? (dx > 0 ? 6 : 4) : (dy > 0 ? 2 : 8);
            done = stepActor(a, d);
          }
        }
      case 0x24:
        a.fixedDir = true;
      case 0x25:
        a.fixedDir = false;
      case 0x26:
        a.through = true;
      case 0x27:
        a.through = false;
      case 0x32:
      case 0x33:
      case 0x34:
        a.pattern = c.id - 0x32;
      case 0x38:
      case 0x39:
        a.pattern = c.id - 0x38 + 3;
      case 0x1d:
        a.speed = arg(0);
      case 0x2c:
        a.graphic = host.charGraphic(arg(0));
      case 0x2d:
        a.opacity = arg(0).toDouble();
      case 0x2f:
        a.rwait = arg(0);
      case 0x15:
        a.x += arg(0);
        a.y += arg(1);
      case 0x36:
        final tx = arg(0), ty = arg(1);
        if (a.x != tx || a.y != ty) {
          final dx = tx - a.x, dy = ty - a.y;
          final d = dx.abs() > dy.abs() ? (dx > 0 ? 6 : 4) : (dy > 0 ? 2 : 8);
          if (stepActor(a, d)) return; // まだ着いていない: 同じ命令を続ける
        }
      default:
        break;
    }
    if (!done && !a.skip) {
      if (++a.blockedFor < 60) return;
    }
    a.blockedFor = 0;
    a.ri++;
  }

  /// 「動作完了までウェイト」で待つ相手。繰り返しのルートとページのいつもの動きは待たない
  bool _waitable(WActor a) => a.moving || (a.route != null && !a.autoRoute && !a.repeat);
  bool get anyMoving => _waitable(hero) || actors.values.any(_waitable);

  /// ページが変わったらそのページの見た目・速さ・いつもの動きに切り替え、いつもの動きを1歩進める
  void _autoMove(WActor a, MapEvent e) {
    final p = erased.contains(e.id) ? null : pageOf(e);
    if (!identical(p, a.curPage)) {
      // ページの絵が同じなら、移動ルートで変えた絵はそのまま（敵がやられ中のページに変わっても消えない）
      final same = p != null && a.curPage != null && p.graphic == a.curPage!.graphic;
      a.curPage = p;
      if (!same) {
        a.graphic = null;
        a.pattern = -1;
        a.opacity = 255;
      }
      a.autoDone = false;
      if (a.autoRoute) {
        a.route = null;
        a.autoRoute = false;
      }
      if (p != null && p.move.length >= 4) a.speed = p.move[0].clamp(0, 6);
    }
    if (p == null || a.route != null || a.moving || p.move.length < 4) return;
    final type = p.move[3];
    if (type == 1) {
      if (a.autoDone || p.route.isEmpty) return;
      a.route = p.route;
      a.ri = 0;
      a.rwait = 0;
      a.autoRoute = true;
      a.repeat = (p.routeFlags & 1) != 0;
      a.skip = (p.routeFlags & 2) != 0;
      if (!a.repeat) a.autoDone = true;
      return;
    }
    if (type != 2 && type != 3) return;
    if (a.autoWait > 0) {
      a.autoWait--;
      return;
    }
    a.autoWait = const [120, 60, 40, 24, 12, 6, 0][p.move[1].clamp(0, 6)];
    if (type == 2) {
      stepActor(a, const [2, 4, 6, 8][rnd.nextInt(4)]);
    } else {
      final dx = hero.x - a.x, dy = hero.y - a.y;
      if (dx == 0 && dy == 0) return;
      final d = dx.abs() > dy.abs() ? (dx > 0 ? 6 : 4) : (dy > 0 ? 2 : 8);
      if (!stepActor(a, d)) {
        final d2 = dx.abs() > dy.abs() ? (dy > 0 ? 2 : 8) : (dx > 0 ? 6 : 4);
        if (dx != 0 && dy != 0) stepActor(a, d2);
      }
    }
  }

  /// イベントの今のページ番号（1から）。ない・消えている・どのページの条件も合わないときは -1
  /// 今のページの影グラフィック番号（キャラ情報 8）。イベントが無ければ -1、ページが無ければ 0。
  /// 悠遠物語のランダムダンジョンは影番号をイベントの種類の目印に使う
  int shadowOf(int id) {
    final m = map;
    if (m == null) return -1;
    for (final e in m.events) {
      if (e.id != id) continue;
      if (erased.contains(id)) return 0;
      final p = pageOf(e);
      return p == null ? 0 : p.shadow;
    }
    return -1;
  }

  int pageNo(int id) {
    final m = map;
    if (m == null || erased.contains(id)) return -1;
    for (final e in m.events) {
      if (e.id != id) continue;
      final p = pageOf(e);
      return p == null ? -1 : e.pages.indexOf(p) + 1;
    }
    return -1;
  }

  EvPage? pageOf(MapEvent e) {
    for (var i = e.pages.length - 1; i >= 0; i--) {
      final p = e.pages[i];
      var ok = true;
      final fr = WFrame(const [], evid: e.id);
      for (var k = 0; k < 4; k++) {
        var (on, op, v, val) = p.condAt(k);
        if (!on) continue;
        // ページ条件の 1000000〜1000009 は「このイベントのセルフ変数」
        if (v >= 1000000 && v < 1000010) v = 1100000 + (v - 1000000);
        if (!compare(get(v, fr), val, op)) {
          ok = false;
          break;
        }
      }
      if (ok) return p;
    }
    return null;
  }

  bool _commonCond(CommonEvent c) {
    if (c.condVar < 1000000 && c.condVar > -1000000 && c.condVar == 0 && c.condVal == 0) return true;
    return compare(get(c.condVar, null), c.condVal, c.condOp);
  }

  /// メインの流れで、イベント（ページ）を始める
  void startEvent(MapEvent e, EvPage p) {
    main.frames.add(WFrame(p.cmds, evid: e.id));
  }

  /// 画面の隅に出す状態（どこで止まっているか）
  String get status {
    if (main.idle) return '';
    final w = main.waiting ?? (main.wait > 0 ? 'wait' : 'run');
    final fr = main.frames.isEmpty ? null : main.frames.last;
    if (fr == null) return '  [$w]';
    final pc = fr.pc.clamp(0, fr.cmds.length - 1);
    final code = fr.cmds.isEmpty ? 0 : fr.cmds[pc].code;
    final ex = [
      if (pendingMap != null) 'map待ち',
      if (message != null) '文章',
      if (main.waiting == 'key') 'k${main.keyWord}',
      if (lastErr.isNotEmpty) 'E:${lastErr.length > 40 ? lastErr.substring(0, 40) : lastErr}',
    ].join(' ');
    return '  [$w ${fr.ceid >= 0 ? 'CE${fr.ceid}' : 'EV${fr.evid}'}:$pc/$code${ex.isEmpty ? '' : ' $ex'}] f$frameNo';
  }

  bool get busy => !main.idle || message != null || choices != null || pendingMap != null;

  /// 自動実行（マップの自動ページ・コモンの自動）を探して始める
  bool _autorun() {
    final m = map;
    if (m != null) {
      for (final e in m.events) {
        if (erased.contains(e.id)) continue;
        final p = pageOf(e);
        if (p != null && p.trigger == 1) {
          tr('自動 EV${e.id}p${e.pages.indexOf(p)}');
          startEvent(e, p);
          return true;
        }
      }
    }
    for (final c in commons) {
      if (c.trigger == 1 && c.cmds.length > 1 && _commonCond(c)) {
        tr('自動 CE${c.id}');
        callCommon(main, c.id, const [], const [], -1);
        return true;
      }
    }
    return false;
  }

  // ------------------------------------------------------------------
  // 1フレーム分
  String lastErr = '';
  int frameNo = 0;
  /// 調査用の足跡（メインの流れで何が始まったか）
  final List<String> trace = [];
  /// 調査用: このコモンイベントの実行を1命令ずつ知らせる
  int traceCe = -9, traceLeft = 0;
  void Function(String)? onTrace;
  void tr(String x) {
    trace.add('f$frameNo $x');
    if (trace.length > 30) trace.removeAt(0);
  }
  void update() {
    frameNo++;
    if (heldDir == 0) dirEaten = false;
    vars[9000028] = frameNo % 10000000; // 経過フレーム数
    if (msgAuto > 0 && message != null && --msgAuto == 0) closeMessage();
    try {
      _updatePics();
    } catch (e) {
      lastErr = 'pic: $e';
    }
    try {
      _updateActors();
    } catch (e) {
      lastErr = 'actor: $e';
    }
    if (pendingMap != null) return;
    _run(main);
    if (main.idle && reserved.isNotEmpty && pendingMap == null) {
      callCommon(main, reserved.removeAt(0), const [], const [], -1);
      _run(main);
    }
    if (main.idle && message == null && choices == null && pendingMap == null && !ended) {
      if (_autorun()) _run(main);
    }
    if (pendingMap != null) return;
    // 並列（マップ）
    final m = map;
    if (m != null) {
      for (var i = 0; i < mapThreads.length && i < m.events.length; i++) {
        final t = mapThreads[i];
        final e = m.events[i];
        if (erased.contains(e.id)) continue;
        if (t.idle) {
          final p = pageOf(e);
          if (p == null || p.trigger != 2) continue;
          t.frames.add(WFrame(p.cmds, evid: e.id));
        }
        _run(t);
        if (pendingMap != null) return;
      }
    }
    // 並列（コモン）
    for (final c in commons) {
      if (c.trigger != 2 && c.trigger != 3) continue;
      if (c.cmds.length <= 1) continue;
      var t = commonThreads[c.id];
      if (t == null || t.idle) {
        if (!_commonCond(c)) continue;
        t ??= commonThreads[c.id] = WThread(ceid: c.id);
        callCommon(t, c.id, const [], const [], -1);
      }
      _run(t!);
      if (pendingMap != null) return;
    }
    _okEdge = _cancelEdge = _subEdge = false;
    _dirEdge = 0;
  }

  /// メッセージを閉じる（画面から）
  void closeMessage() {
    if (message != null) {
      _endMessage();
      if (main.waiting == 'msg') main.waiting = null;
    }
  }

  /// 選択肢を選んだ（idx: 0始まり、-1 はキャンセル）
  void choose(int idx) {
    if (choices == null) return;
    choices = null;
    final fr = main.frames.isEmpty ? null : main.frames.last;
    if (main.waiting == 'choice' && fr != null) {
      main.waiting = null;
      if (idx < 0) {
        _branch(fr, main.choiceAt, null, special: 421);
      } else {
        _branch(fr, main.choiceAt, idx);
      }
    }
  }

  void mapLoaded() {
    pendingMap = null;
    heroLanded = false;
    for (final t in [main, ...commonThreads.values]) {
      if (t.waiting == 'map') t.waiting = null;
    }
  }

  void _updatePics() {
    if (freezeReq && transLen > 0 && ++transT >= transLen) {
      freezeReq = false;
      transLen = 0;
    }
    if (toneLeft > 0) {
      toneLeft--;
      tone = toneTo + (toneFrom - toneTo) * toneLeft / math.max(1, toneTotal);
    }
    final gone = <int>[];
    pics.forEach((k, p) {
      if (p.moveLeft > 0) {
        p.moveLeft--;
        final r = p.moveLeft / math.max(1, p.moveTotal);
        p.x = p.tx + (p.fx - p.tx) * r;
        p.y = p.ty + (p.fy - p.ty) * r;
        p.opacity = p.to + (p.fo - p.to) * r;
        p.zoom = p.tz + (p.fz - p.tz) * r;
        if (p.moveLeft == 0 && p.erasing) gone.add(k);
      }
      if (p.autoMode != 0 && ++p.autoCount >= math.max(1, p.autoWait)) {
        p.autoCount = 0;
        var n = p.pattern + p.autoStep;
        if (p.autoMode == 3) {
          if (n > p.autoTo || n < p.autoFrom) {
            p.autoStep = -p.autoStep;
            n = p.pattern + p.autoStep;
          }
        } else if (n > p.autoTo) {
          if (p.autoMode == 1) {
            p.autoMode = 0;
            n = p.autoTo;
          } else {
            n = p.autoFrom;
          }
        }
        p.pattern = n;
      }
      if (p.shakeLeft > 0) p.shakeLeft--;
    });
    // 画面のシェイク
    if (shakeLeft > 0) {
      shakeLeft--;
      final t = shakeLeft * (shakeSpeed + 1) * 0.35;
      final d = math.sin(t) * shakePower * 2.0;
      shakeX = shakeHoriz ? d : 0;
      shakeY = shakeHoriz ? 0 : d;
    } else {
      shakeX = shakeY = 0;
    }
    // 画面スクロール（主人公からのずれ、ピクセル）
    if (scrollX != scrollTX || scrollY != scrollTY) {
      final sp = scrollSpeed;
      double step(double a, double b) => (b - a).abs() <= sp ? b : a + (b > a ? sp : -sp);
      scrollX = step(scrollX, scrollTX);
      scrollY = step(scrollY, scrollTY);
    }
    for (final k in gone) {
      pics.remove(k);
    }
  }

  // ------------------------------------------------------------------
  void callCommon(WThread t, int cid, List<int> nums, List<String> ss, int retVar, {int evid = -1}) {
    if (cid < 0 || cid >= commons.length) return;
    final c = commons[cid];
    if (identical(t, main)) tr('CE$cid${nums.isEmpty ? '' : nums}');
    for (var i = 0; i < nums.length; i++) {
      cself[cid * 100 + i] = nums[i];
    }
    for (var i = 0; i < ss.length; i++) {
      cself[cid * 100 + 5 + i] = ss[i];
    }
    // コモンの中の「このイベント」は呼び出したマップイベント
    final f = WFrame(c.cmds, ceid: cid, evid: evid);
    if (retVar != -1 && c.retIdx >= 0) {
      f.retVar = retVar;
      f.retIdx = c.retIdx;
    }
    t.frames.add(f);
  }

  void _run(WThread t) {
    if (t.wait > 0) {
      t.wait--;
      if (t.wait > 0) return;
    }
    if (t.waiting == 'move') {
      if (t.moveWho != null ? t.moveWho!.route != null : anyMoving) return;
      t.waiting = null;
    }
    if (t.waiting == 'scroll') {
      if (scrolling) return;
      t.waiting = null;
    }
    if (t.waiting == 'key') {
      _pollKey(t);
      if (t.waiting != null) return;
    }
    if (t.waiting != null) return;
    var budget = 30000;
    while (t.frames.isNotEmpty && t.wait == 0 && t.waiting == null && budget-- > 0) {
      final fr = t.frames.last;
      if (fr.pc >= fr.cmds.length) {
        t.frames.removeLast();
        if (fr.retVar != -1 && t.frames.isNotEmpty) {
          final x = cself[fr.ceid * 100 + fr.retIdx] ?? 0;
          final caller = t.frames.last;
          if (isStr(fr.retVar)) {
            sets(fr.retVar, '$x', caller);
          } else {
            set(fr.retVar, _toInt(x), caller);
          }
        }
        continue;
      }
      final c = fr.cmds[fr.pc];
      final pc0 = fr.pc;
      try {
        _exec(t, fr, c);
      } catch (e) {
        if (log.length < 200) log.add('エラー ${c.code}: $e');
        lastErr = '${c.code}: $e';
      }
      if (traceLeft > 0 && fr.ceid == traceCe && onTrace != null) {
        traceLeft--;
        var v = '';
        try {
          if (c.code == 121 && c.args.isNotEmpty) v = ' → ${get(c.args[0], fr)}';
          if (c.code == 250 && c.args.length > 4) v = ' → ${get(c.args[4], fr)}';
        } catch (_) {}
        onTrace!('CE${fr.ceid}:$pc0 ${c.code} ${c.args}${c.strs.isEmpty ? '' : ' ${c.strs}'}$v');
      }
      if (pendingMap != null) break;
    }
  }

  void _pollKey(WThread t) {
    final fr = t.frames.isEmpty ? null : t.frames.last;
    final word = t.keyWord;
    final opt = word & 0xff;
    var v = 0;
    if ((opt & 0x10) != 0 && _okEdge) v = 10;
    if (v == 0 && (opt & 0x20) != 0 && _cancelEdge) v = 11;
    if (v == 0 && (opt & 0x40) != 0 && _subEdge) v = 12;
    if (v == 0 && (opt & 0x0f) != 0 && _dirEdge != 0) {
      v = _dirEdge;
      // 並列のキー待ち（メニューを開くキーの監視など）では止めない
      if (identical(t, main)) dirEaten = true;
    }
    if (v != 0) {
      // 受け取った押下は使い切る（同じフレームの次のキー入力待ちが同じ押下で抜けてしまい、値段入力がすぐ閉じた）
      if (v == 10) {
        _okEdge = false;
      } else if (v == 11) {
        _cancelEdge = false;
      } else if (v == 12) {
        _subEdge = false;
      } else {
        _dirEdge = 0;
      }
      set(t.keyVar, v, fr);
      t.waiting = null;
    }
  }

  /// キーボード(1)・パッド(2)の直接判定。押しているボタンをゲームのキー設定のコードにする
  int _keyDevice(int word, int type, int codeArg, WFrame? fr) {
    final pad = type == 2;
    final specific = ((word >> 12) & 0x0f) == 1;
    final held = _heldSlotList();
    if (specific) {
      final want = get(codeArg, fr);
      for (final k in held) {
        if (_slotCode(k, pad) == want) return 1;
      }
      return 0;
    }
    for (final k in held) {
      return _slotCode(k, pad);
    }
    return 0;
  }

  int _keyNow(int word, [int codeArg = 0, WFrame? fr]) {
    final opt = word & 0xff;
    final type = (word >> 8) & 0x0f;
    if (type == 1 || type == 2) return _keyDevice(word, type, codeArg, fr);
    if (type != 0) return 0;
    if ((opt & 0x10) != 0 && heldOk) return 10;
    if ((opt & 0x20) != 0 && heldCancel) return 11;
    if ((opt & 0x40) != 0 && heldSub) return 12;
    if ((opt & 0x0f) != 0 && heldDir != 0) return heldDir;
    return 0;
  }

  // ---- 分岐の位置探し
  (List<(int, int)>, int) _cases(List<Cmd> cmds, int i, int ind) {
    final out = <(int, int)>[];
    var j = i + 1;
    while (j < cmds.length) {
      final c = cmds[j];
      if (c.indent < ind || (c.indent == ind && c.code == 499)) break;
      if (c.indent == ind && (c.code == 401 || c.code == 402 || c.code == 420 || c.code == 421)) out.add((c.code, j));
      j++;
    }
    return (out, j);
  }

  void _branch(WFrame fr, int i, int? k, {int? special}) {
    final ind = fr.cmds[i].indent;
    final (cs, end) = _cases(fr.cmds, i, ind);
    int? tgt;
    if (k != null) {
      final n401 = [for (final c in cs) if (c.$1 == 401) c.$2];
      if (k >= 0 && k < n401.length) tgt = n401[k];
    }
    if (tgt == null && special != null) {
      for (final c in cs) {
        if (c.$1 == special) tgt = c.$2;
      }
    }
    if (tgt == null) {
      for (final c in cs) {
        if (c.$1 == 420) tgt = c.$2;
      }
    }
    fr.pc = (tgt ?? end) + 1;
  }

  int? _loopStart(WFrame fr, int i) {
    final ind = fr.cmds[i].indent;
    for (var j = i - 1; j >= 0; j--) {
      final d = fr.cmds[j];
      if (d.indent == ind && (d.code == 170 || d.code == 179)) return j;
      if (d.indent < ind) return null;
    }
    return null;
  }

  int _loopEnd(WFrame fr, int j) {
    final ind = fr.cmds[j].indent;
    for (var k = j + 1; k < fr.cmds.length; k++) {
      final d = fr.cmds[k];
      if (d.indent == ind && d.code == 498) return k;
      if (d.indent < ind) return k - 1;
    }
    return fr.cmds.length;
  }

  int? _enclosingLoop(WFrame fr, int i) {
    var ind = fr.cmds[i].indent;
    for (var j = i - 1; j >= 0; j--) {
      final d = fr.cmds[j];
      if (d.indent < ind) {
        if (d.code == 170 || d.code == 179) return j;
        ind = d.indent;
      }
    }
    return null;
  }

  int _calc(int x, int y, int op) {
    switch (op) {
      case 0:
        return x + y;
      case 1:
        return x - y;
      case 2:
        return x * y;
      case 3:
        return y == 0 ? 0 : x ~/ y;
      case 4:
        return y == 0 ? 0 : x.remainder(y);
      case 5:
        return x & y;
      case 6:
        final lo = math.min(x, y), hi = math.max(x, y);
        return lo + rnd.nextInt(hi - lo + 1);
    }
    return x;
  }

  int _assign(int old, int v, int op) {
    switch (op) {
      case 0:
        return v;
      case 1:
        return old + v;
      case 2:
        return old - v;
      case 3:
        return old * v;
      case 4:
        return v == 0 ? old : old ~/ v;
      case 5:
        return v == 0 ? old : old.remainder(v);
      case 6:
        return math.max(old, v);
      case 7:
        return math.min(old, v);
      case 8:
        return v.abs();
    }
    return v;
  }

  // ------------------------------------------------------------------
  void _exec(WThread t, WFrame fr, Cmd c) {
    final a = c.args, st = c.strs;
    final i = fr.pc;
    fr.pc++;
    int g(int v) => get(v, fr);
    int arg(int k) => k < a.length ? a[k] : 0;
    switch (c.code) {
      case 0:
      case 99:
      case 103:
      case 105:
      case 106:
      case 107:
      case 499:
      case 212:
        return;
      case 401:
      case 402:
      case 420:
      case 421:
        // ケースの中を終えた → 分岐の終わりへ
        final ind = c.indent;
        var j = i + 1;
        while (j < fr.cmds.length && !(fr.cmds[j].indent == ind && fr.cmds[j].code == 499)) {
          if (fr.cmds[j].indent < ind) break;
          j++;
        }
        fr.pc = j + 1;
        return;
      case 121:
        _setVar(fr, a);
        return;
      case 111:
        final n = arg(0) & 0x0f;
        int? hit;
        for (var k = 0; k < n; k++) {
          final v = arg(1 + k * 3), val = arg(2 + k * 3), op = arg(3 + k * 3);
          final rhs = (op & 0x10) != 0 ? val : g(val);
          if (compare(g(v), rhs, op & 0x0f)) {
            hit = k;
            break;
          }
        }
        _branch(fr, i, hit);
        return;
      case 112:
        final n = arg(0) & 0x0f;
        int? hit;
        for (var k = 0; k < n; k++) {
          final vw = arg(1 + k);
          final op = (vw >> 24) & 0xff, v = vw & 0xffffff;
          final lhs = gets(v, fr);
          final rhs = (op & 1) != 0 ? gets(arg(1 + n + k), fr) : expand(k < st.length ? st[k] : '', fr);
          final o = op >> 4;
          final ok = switch (o) {
            0 => lhs == rhs,
            1 => lhs != rhs,
            2 => lhs.contains(rhs),
            3 => lhs.startsWith(rhs),
            _ => false,
          };
          if (n == 1 && (op & 1) != 0) _note('比較 "$lhs" と "$rhs" → $ok');
          if (ok) {
            hit = k;
            break;
          }
        }
        _branch(fr, i, hit);
        return;
      case 122:
        if (!_setStr(t, fr, a, st)) fr.pc = i; // 読み込み待ち
        return;
      case 124:
        _varPlus(fr, a);
        return;
      case 250:
        _db(fr, a, st);
        return;
      case 170:
        return;
      case 179:
        final cnt = g(arg(0));
        fr.loops[i] = cnt;
        if (cnt <= 0) fr.pc = _loopEnd(fr, i) + 1;
        return;
      case 498:
        final s0 = _loopStart(fr, i);
        if (s0 == null) return;
        if (fr.cmds[s0].code == 179) {
          fr.loops[s0] = (fr.loops[s0] ?? 0) - 1;
          if ((fr.loops[s0] ?? 0) <= 0) return;
        }
        fr.pc = s0 + 1;
        // 無限ループで止まらないように、1周ごとに少し休む
        if (fr.cmds[s0].code == 170) t.wait = 0;
        return;
      case 171:
        final j = _enclosingLoop(fr, i);
        if (j != null) fr.pc = _loopEnd(fr, j) + 1;
        return;
      case 176:
        // ループの先頭へ戻る: 終わり（498）を通して回数ループの残り回数も減らす
        final j = _enclosingLoop(fr, i);
        if (j != null) fr.pc = _loopEnd(fr, j);
        return;
      case 213:
        final name = st.isEmpty ? '' : st[0];
        for (var j = 0; j < fr.cmds.length; j++) {
          final d = fr.cmds[j];
          if (d.code == 212 && d.strs.isNotEmpty && d.strs[0] == name) {
            fr.pc = j + 1;
            return;
          }
        }
        return;
      case 172:
        fr.pc = fr.cmds.length;
        return;
      case 173:
        if (arg(0) == -2 || arg(0) == fr.evid) {
          if (fr.evid >= 0) erased.add(fr.evid);
          // そのイベントの処理だけ終える（コモンから呼ばれたマップイベントが自分を消しても、呼んだ側は続く）
          var k = t.frames.length - 1;
          while (k > 0 && !(t.frames[k].ceid < 0 && t.frames[k].evid == fr.evid)) {
            k--;
          }
          t.frames.removeRange(k, t.frames.length);
        } else if (arg(0) >= 0) {
          erased.add(g(arg(0)));
        }
        return;
      case 174:
        toTitle = true;
        ended = true;
        t.frames.clear();
        return;
      case 175:
        ended = true;
        t.frames.clear();
        return;
      case 160:
        transTime = arg(0) < 0 ? 0 : (arg(1) & 0xffff);
        return;
      case 161:
        freezeReq = true;
        transT = 0;
        transLen = 0;
        return;
      case 162:
        if (!freezeReq) return;
        if (transTime <= 0) {
          freezeReq = false;
          return;
        }
        transT = 0;
        transLen = transTime;
        t.wait = transTime;
        return;
      case 180:
        // 待ち n は「この命令のフレームを1つ目」と数える（背景を並べて流すときの継ぎ目対策）
        t.wait = math.max(0, g(arg(0)));
        return;
      case 210:
      case 300:
        _call(t, fr, a, st, c.code);
        return;
      case 150:
        _pic(fr, a, st);
        return;
      case 151:
        // 画面の色調: 色は R,G,B（各0〜200、100で通常）。最上位バイトの bit0 はフラッシュ（その色から元に戻る）
        final int r, gg, b, time, flags;
        if (a.length >= 5) {
          flags = (arg(0) >> 24) & 0xff;
          time = g(arg(1));
          r = g(arg(2));
          gg = g(arg(3));
          b = g(arg(4));
        } else {
          final col = arg(0); // 色は数値そのもの（変数として読まない）
          flags = (col >> 24) & 0xff;
          r = col & 0xff;
          gg = (col >> 8) & 0xff;
          b = (col >> 16) & 0xff;
          time = g(arg(1));
        }
        final to = ((r + gg + b) / 3).toDouble();
        if ((flags & 1) != 0) {
          tone = toneFrom = to;
          toneTo = 100;
          toneLeft = toneTotal = math.max(1, time);
        } else if (time <= 0) {
          tone = toneTo = to;
          toneLeft = 0;
        } else {
          toneFrom = tone;
          toneTo = to;
          toneLeft = toneTotal = time;
        }
        return;
      case 101:
        _showMessage(expand(st.isEmpty ? '' : st[0], fr));
        t.waiting = 'msg';
        if (!identical(t, main)) {
          // 並列から出た文章は、待たずに流す
          t.waiting = null;
        }
        return;
      case 102:
        choices = [for (final s in st) expand(s, fr)];
        final opt = arg(0);
        choiceCancel = (opt >> 4) & 0x0f;
        choiceIdx = 0;
        while (choiceIdx < choices!.length - 1 && plainText(choices![choiceIdx]).trim().isEmpty) {
          choiceIdx++;
        }
        t.waiting = 'choice';
        t.choiceAt = i;
        return;
      case 123:
        final word = arg(1);
        if ((word & 0x80) != 0 && ((word >> 8) & 0x0f) != 0) {
          final v = _keyNow(word, arg(2), fr);
          if (v == 0) {
            fr.pc = i; // 押されるまで待つ
            t.wait = 1;
            return;
          }
          set(arg(0), v, fr);
          return;
        }
        if ((word & 0x80) != 0 && ((word >> 8) & 0x0f) == 0) {
          t.waiting = 'key';
          t.keyVar = arg(0);
          t.keyWord = word;
          _pollKey(t);
          return;
        }
        set(arg(0), _keyNow(word, arg(2), fr), fr);
        return;
      case 130:
        _move(fr, a);
        if (pendingMap != null) t.waiting = 'map';
        return;
      case 140:
        final w = arg(0);
        final proc = w & 0x0f, kind = (w >> 4) & 0x0f, entry = (w >> 8) & 0xffff, type = (w >> 24) & 0xff;
        if (kind > 2) return;
        if (type == 0xff) {
          host.playSound(kind, '', 100, 100, 0); // 止める
          return;
        }
        if (proc != 0) return; // 先読み・解放は無視
        if (type == 0) {
          soundEntry(kind, entry);
        } else if (type == 1) {
          soundEntry(kind, g(arg(2)));
        } else if (type == 2) {
          final f = st.isEmpty ? '' : expand(st[0], fr);
          host.playSound(kind, f, a.length > 4 ? a[4] : 100, a.length > 5 ? a[5] : 100, a.length > 6 ? a[6] : 0);
        }
        return;
      case 280:
        final w = arg(0);
        final ty = (w >> 8) & 0xff;
        if (ty == 2) {
          shakeLeft = 0;
        } else {
          shakePower = w & 0x0f;
          shakeSpeed = (w >> 4) & 0x0f;
          shakeHoriz = ty == 1;
          shakeLeft = math.max(1, g(arg(1)));
        }
        return;
      case 281:
        final w = arg(0);
        final sop = w & 0x0f, spd = (w >> 4) & 0x0f;
        final px = ((w >> 8) & 2) != 0;
        scrollSpeed = const [0.125, 0.25, 0.5, 1, 2, 4, 8, 16, 99999, 32][spd.clamp(0, 9)].toDouble();
        if (sop == 0) {
          final unit = px ? 1 : 16;
          scrollTX += g(arg(1)) * unit;
          scrollTY += g(arg(2)) * unit;
        } else if (sop == 1) {
          scrollTX = scrollTY = 0;
        }
        if (((w >> 8) & 1) != 0 && scrolling) t.waiting = 'scroll';
        return;
      case 290:
        _effect(fr, a);
        return;
      case 230:
        heroFree = true;
        return;
      case 231:
        heroFree = false;
        return;
      case 211:
        final id = g(arg(0));
        if (id >= 600000 && id < 700000) {
          if (fr.ceid >= 0) reserved.add(fr.ceid + (id - 600100));
        } else {
          reserved.add(id >= 500000 ? id - 500000 : id);
        }
        return;
      case 201:
        // 動作指定だけは -1 = このイベント、-2 = 主人公、-3 以降 = 仲間（未対応）
        var tg = arg(0);
        if (tg >= 1000000) tg = get(tg, fr);
        final WActor? who = tg == -2
            ? hero
            : tg == -1
                ? (fr.evid >= 0 ? actors[fr.evid] : null)
                : tg < -2
                    ? null
                    : actors[tg];
        if (who == null || c.route == null) return;
        // 変数で書かれた引数（画像番号 1100002 など）は、命令を出したイベントの値で決める
        who.route = [
          for (final rc in c.route!)
            RouteCmd(rc.id, [
              for (var k = 0; k < rc.args.length; k++)
                // 変数操作（28）の書き込み先と、動いている本人の変数（1100000台）はそのまま残す
                (rc.id == 28 && k == 0) || (rc.args[k] >= 1100000 && rc.args[k] < 1100010)
                    ? rc.args[k]
                    : (rc.args[k] >= 1000000 && rc.args[k] < 10000000)
                        ? get(rc.args[k], fr)
                        : rc.args[k]
            ])
        ];
        who.ri = 0;
        who.rwait = 0;
        who.autoRoute = false;
        who.repeat = (c.moveFlags & 1) != 0;
        who.skip = (c.moveFlags & 2) != 0;
        if ((c.moveFlags & 4) != 0 && !who.repeat) {
          t.waiting = 'move';
          t.moveWho = who;
        }
        return;
      case 202:
        t.waiting = 'move';
        t.moveWho = null;
        return;
      case 242:
        final m = map;
        final tiles = m?.tiles;
        if (m == null || tiles == null) return;
        final layer = g(arg(0)) - 1, x0 = g(arg(1)), y0 = g(arg(2)), w = g(arg(3)), h = g(arg(4)), chipv = g(arg(5));
        final L = layer < 0 ? 0 : layer;
        if (L >= m.layers) return;
        for (var x = x0; x < x0 + w; x++) {
          for (var y = y0; y < y0 + h; y++) {
            if (x < 0 || y < 0 || x >= m.width || y >= m.height) continue;
            tiles[L * m.width * m.height + x * m.height + y] = chipv;
          }
        }
        tilesChanged = true;
        return;
      case 220:
        final file = _saveName(arg(1), fr);
        if (arg(0) == 0) {
          slots[file] = snapshot();
          _note('セーブ $file');
          host.storeChanged();
        } else {
          final sn = slots[file];
          if (sn == null) {
            _note('ロード失敗（無い） $file');
            return;
          }
          _note('ロード $file');
          restore(sn);
        }
        return;
      case 221:
        final file = _saveName(arg(1), fr);
        final sn = slots[file];
        final sv = saves[file];
        final src = arg(2);
        Object? x;
        if (src == 9000024) {
          x = (sv != null || sn != null) ? 1 : 0;
        } else if (sn != null) {
          x = _snapGet(sn, src);
        } else {
          x = sv?[src];
        }
        final dst = arg(0);
        if (isStr(dst)) {
          sets(dst, '${x ?? ''}', fr);
        } else {
          set(dst, _toInt(x), fr);
        }
        return;
      case 222:
        final file = _saveName(arg(1), fr);
        final src = arg(0), dst = arg(2);
        final sn = slots[file];
        final v = isStr(dst) ? gets(src, fr) : g(src);
        if (sn != null) {
          if (isStr(dst)) {
            (sn['strs'] as Map)['$dst'] = v;
          } else {
            (sn['vars'] as Map)['$dst'] = v;
          }
        } else {
          final m = saves.putIfAbsent(file, () => {});
          m[dst] = v;
        }
        host.storeChanged();
        return;
      case 241:
        // タイルセット切り替え（いまのマップの見た目と通行設定を別のセットにする）
        tilesetReq = g(arg(0));
        return;
      case 177:
      case 178:
        // ピクチャ以外の画面の一時停止／再開（見た目への影響は小さいので何もしない）
        return;
      case 125:
        // キーの自動入力（リプレイ・錬金用）。未対応
        return;
      case 126:
        // キー入力の禁止／許可。文章中やイベント中はもともと主人公は動かないので、今は何もしない
        return;
      case 270:
        // パーティのグラフィック。メンバー番号は 1 が主人公（システム文字列 9900010〜 に入る）
        final opt = arg(0);
        final op = opt & 0x0f;
        if (op == 1 || op == 2) {
          final member = g(arg(1));
          final f = ((opt >> 8) & 1) != 0 ? gets(arg(2), fr) : (st.isEmpty ? '' : st[0]);
          if (member >= 1 && member <= 5) strs[9900009 + member] = f;
          if (member <= 1) {
            heroGraphic = f;
            heroGraphicSet = true;
          }
          _note('パーティ画像 $member ← $f');
        } else if (op == 0 && opt < 16) {
          final member = g(arg(1));
          if (member >= 1 && member <= 5) strs[9900009 + member] = '';
          if (member <= 1) {
            heroGraphic = '';
            heroGraphicSet = true;
          }
        }
        return;
      default:
        if (log.length < 300) log.add('未対応 ${c.code}');
    }
  }

  String _saveName(int v, WFrame fr) {
    if (isStr(v)) return gets(v, fr).replaceAll('\\', '/');
    final n = get(v, fr);
    return 'Save/SaveData${n.toString().padLeft(2, '0')}.sav';
  }

  // ------------------------------------------------------------------
  // セーブ・ロード
  final Map<String, Map<String, dynamic>> slots = {}; // セーブデータ（ファイル名ごと）
  final Set<String> written = {}; // ゲームが書き出したファイル

  Map<String, dynamic> snapshot() => {
        'vars': {for (final e in vars.entries) '${e.key}': e.value},
        'strs': {for (final e in strs.entries) '${e.key}': e.value},
        'mself': Map<String, int>.from(mself),
        'cself': {for (final e in cself.entries) '${e.key}': e.value},
        'cdb': [
          for (final t in cdb.types) [t.ints.map((r) => List<int>.from(r)).toList(), t.strs.map((r) => List<String>.from(r)).toList()]
        ],
        'map': mapId,
        'x': hero.x,
        'y': hero.y,
        'dir': hero.dir,
        'hg': heroGraphic,
        'time': DateTime.now().toIso8601String(),
      };

  Object? _snapGet(Map<String, dynamic> sn, int v) {
    if (isStr(v)) return (sn['strs'] as Map)['$v'] ?? '';
    return (sn['vars'] as Map)['$v'] ?? 0;
  }

  void restore(Map<String, dynamic> sn) {
    vars
      ..clear()
      ..addAll({for (final e in (sn['vars'] as Map).entries) int.parse(e.key as String): (e.value as num).toInt()});
    strs
      ..clear()
      ..addAll({for (final e in (sn['strs'] as Map).entries) int.parse(e.key as String): '${e.value}'});
    vars.addAll({9000115: 330, 9000116: 640, 9000117: 480});
    mself
      ..clear()
      ..addAll({for (final e in (sn['mself'] as Map).entries) e.key as String: (e.value as num).toInt()});
    cself
      ..clear()
      ..addAll({for (final e in (sn['cself'] as Map).entries) int.parse(e.key as String): e.value is num ? (e.value as num).toInt() : '${e.value}'});
    final db = sn['cdb'] as List?;
    if (db != null) {
      for (var i = 0; i < db.length && i < cdb.types.length; i++) {
        final t = cdb.types[i];
        final rows = db[i] as List;
        final ints = rows[0] as List, ss = rows[1] as List;
        t.ints
          ..clear()
          ..addAll([for (final r in ints) [for (final x in r as List) (x as num).toInt()]]);
        t.strs
          ..clear()
          ..addAll([for (final r in ss) [for (final x in r as List) '$x']]);
      }
    }
    heroGraphic = (sn['hg'] as String?) ?? heroGraphic;
    heroGraphicSet = heroGraphic.isNotEmpty;
    // 動いているものを全部止めて、保存した場所へ
    for (final t in [main, ...mapThreads, ...commonThreads.values]) {
      t.frames.clear();
      t.waiting = null;
      t.wait = 0;
    }
    commonThreads.clear();
    _endMessage();
    choices = null;
    pics.clear();
    tone = toneFrom = toneTo = 100;
    toneLeft = 0;
    hero.dir = (sn['dir'] as num?)?.toInt() ?? 2;
    pendingMap = ((sn['map'] as num).toInt(), (sn['x'] as num).toInt(), (sn['y'] as num).toInt());
    restoredMap = true;
  }

  /// 今のマップに入り直すとき（ロード直後）、マップ移動として扱う
  bool restoredMap = false;

  /// 残しておくデータ（セーブ・書き出したファイル・変数ファイル）
  Map<String, dynamic> storeJson() => {
        'slots': slots,
        'files': {for (final k in written) k: files[k] ?? ''},
        'saves': {
          for (final e in saves.entries) e.key: {for (final v in e.value.entries) '${v.key}': v.value}
        },
      };

  void loadStore(Map<String, dynamic> j) {
    final sl = j['slots'] as Map?;
    if (sl != null) {
      for (final e in sl.entries) {
        slots[e.key as String] = Map<String, dynamic>.from(e.value as Map);
      }
    }
    final fs = j['files'] as Map?;
    if (fs != null) {
      for (final e in fs.entries) {
        files[e.key as String] = '${e.value}';
        written.add(e.key as String);
      }
    }
    final sv = j['saves'] as Map?;
    if (sv != null) {
      for (final e in sv.entries) {
        saves[e.key as String] = {
          for (final v in (e.value as Map).entries) int.parse(v.key as String): v.value is num ? (v.value as num).toInt() : '${v.value}'
        };
      }
    }
  }

  /// フォルダ内のファイル名（改行区切り）
  String listFolder(String dir) {
    var d = dir.replaceAll('\\', '/');
    if (d.endsWith('/')) d = d.substring(0, d.length - 1);
    final names = <String>{};
    for (final k in [...slots.keys, ...written, ...saves.keys]) {
      final i = k.lastIndexOf('/');
      final folder = i < 0 ? '' : k.substring(0, i);
      if (folder.toLowerCase() == d.toLowerCase()) names.add(k.substring(i + 1));
    }
    final l = names.toList()..sort();
    return l.join('\n');
  }

  void _setVar(WFrame fr, List<int> a) {
    if (a.length < 4) return;
    final tgt = a[0], l = a[1], r = a[2], word = a[3];
    final opt = word & 0xff, ops = (word >> 8) & 0xff;
    var aop = ops & 0x0f;
    final cop = ops >> 4;
    // DB の直接指定: 代入先が 11xx000000 などで、a[4..6] にタイプ・データ・項目（変数可）
    int? dbT, dbD, dbF;
    if (a.length >= 7) {
      if (tgt < 1000000000) return;
      dbT = get(a[4], fr);
      dbD = get(a[5], fr);
      dbF = get(a[6], fr);
    }
    var L = (opt & 0x04) != 0 ? l : get(l, fr);
    var R = (opt & 0x08) != 0 ? r : get(r, fr);
    if ((opt & 0x20) != 0) L = get(L, fr);
    if ((opt & 0x40) != 0) R = get(R, fr);
    var val = cop == 0x0f ? L : _calc(L, R, cop);
    if (aop >= 9 && aop <= 11) {
      if (aop == 9) {
        val = (math.atan2(R, L) * 180 / math.pi * 100).round();
      } else if (aop == 10) {
        val = (math.sin(L / 10 * math.pi / 180) * 1000).round();
      } else {
        val = (math.cos(L / 10 * math.pi / 180) * 1000).round();
      }
      aop = 0;
    }
    if (dbT != null) {
      final kind = (tgt - 1000000000) ~/ 100000000;
      final db = kind == 1 ? cdb : (kind == 3 ? sdb : udb);
      final old = _toInt(dbGet(db, dbT, dbD!, dbF!));
      dbSet(db, dbT, dbD, dbF, _assign(old, val, aop));
      return;
    }
    final tg = (opt & 0x10) != 0 ? get(tgt, fr) : tgt;
    var end = tg;
    if (a.length > 4) {
      // 範囲指定（0x10000）: a[4] は「あといくつ」（tg ～ tg+a[4]）
      if (((word >> 16) & 1) != 0 && a[4] >= 0 && a[4] < 10000) {
        end = tg + a[4];
      } else if (a[4] > tg && a[4] - tg < 10000) {
        end = a[4];
      }
    }
    // 「X *= A / B」は X * A / B、「X /= A / B」は X * B / A として計算する（切り捨て誤差を防ぐウディタの仕様）
    final mulDiv = cop == 3 && (aop == 3 || aop == 4);
    for (var x = tg; x <= end; x++) {
      if (isStr(x)) {
        sets(x, '$val', fr);
      } else if (mulDiv) {
        final o = get(x, fr);
        final (m, d) = aop == 3 ? (L, R) : (R, L);
        set(x, d == 0 ? o : (o * m) ~/ d, fr);
      } else {
        set(x, _assign(get(x, fr), val, aop), fr);
      }
    }
  }

  /// 文字列操作。ファイル読み込みでまだ読めていないときは false（もう一度実行する）
  bool _setStr(WThread t, WFrame fr, List<int> a, List<String> st) {
    if (a.length < 2) return true;
    var tgt = a[0];
    final word = a[1];
    final ctype = word & 0x0f, vtype = (word >> 4) & 0x0f, op = (word >> 8) & 0x0f;
    if (vtype == 1) tgt = get(tgt, fr);
    String src;
    if (ctype == 0) {
      src = st.isEmpty ? '' : expand(st[0], fr);
    } else if (ctype == 1 || ctype == 2) {
      src = a.length > 2 ? gets(a[2], fr) : '';
    } else {
      src = '';
    }
    final old = gets(tgt, fr);
    switch (op) {
      case 0:
        sets(tgt, src, fr);
      case 1:
        sets(tgt, old + src, fr);
      case 2:
        sets(tgt, src.split('\n').first, fr);
      case 3:
        final p = src.indexOf('\n');
        sets(tgt, p < 0 ? src : src.substring(0, p), fr);
        if (ctype == 1 && a.length > 2) sets(a[2], p < 0 ? '' : src.substring(p + 1), fr);
      case 4:
        sets(tgt, src.isEmpty ? '' : src.substring(0, 1), fr);
        if (ctype == 1 && a.length > 2) sets(a[2], src.isEmpty ? '' : src.substring(1), fr);
      case 5:
        final path = src.replaceAll('\\', '/');
        final got = files[path];
        if (got != null) {
          sets(tgt, got, fr);
          return true;
        }
        if (!reading.contains(path)) {
          reading.add(path);
          host.readText(path).then((v) {
            var s = v ?? '<NoFile>';
            if (s.startsWith('\ufeff')) s = s.substring(1);
            files[path] = s;
            reading.remove(path);
            _note('読込 $path → ${s.length > 20 ? '${s.substring(0, 20)}…' : s}');
          }, onError: (e) {
            files[path] = '<NoFile>';
            reading.remove(path);
            _note('読込失敗 $path: $e');
          });
        }
        t.wait = 1;
        return false;
      case 6:
        final path = (st.isEmpty ? src : expand(st[0], fr)).replaceAll('\\', '/');
        files[path] = old;
        written.add(path);
        host.storeChanged();
      case 7:
        sets(tgt, listFolder(src), fr);
      case 8:
        sets(tgt, old.replaceAll(src, ''), fr);
      case 9:
        if (st.length > 1) sets(tgt, old.replaceAll(expand(st[0], fr), expand(st[1], fr)), fr);
      case 10:
        final p = old.indexOf(src);
        if (p >= 0) sets(tgt, old.substring(p + src.length), fr);
      case 11:
        final p = old.indexOf(src);
        if (p >= 0) sets(tgt, old.substring(0, p), fr);
      default:
        break;
    }
    return true;
  }

  void _varPlus(WFrame fr, List<int> a) {
    if (a.length < 2) return;
    final tgt = a[0], word = a[1];
    final typ = (word >> 12) & 0x0f, aop = (word >> 8) & 0x0f;
    var v = 0;
    if (typ == 1 && a.length > 3) {
      // キャラの指定は動作指定と同じ: -1 = このイベント、-2 = 主人公、-3 以降 = 仲間（主人公で代用）
      var who = a[2];
      if (who >= 1000000) who = get(who, fr);
      if (who == -1) {
        who = fr.evid >= 0 ? fr.evid : -1;
      } else if (who <= -2) {
        who = -1;
      }
      v = host.charInfo(who, a[3]);
    } else if (typ == 2 && a.length > 3) {
      // 位置の情報: (word >> 16) の 5〜7 = レイヤー1〜3のチップ番号（世界地図の道で確認）、1 = そこにいるイベントの番号（無ければ -1）
      final sub = (word >> 16) & 0x0f;
      final x = get(a[2], fr), y = get(a[3], fr);
      final m = map;
      if (m != null) {
        if (sub >= 5 && sub <= 7) {
          v = sub - 5 < m.layers ? m.tile(sub - 5, x, y) : 0;
        } else if (sub == 4) {
          // 4 = いちばん上の（空でない）チップ。ランダムダンジョンが見本の床・壁を読むのに使う（推定）
          v = 0;
          for (var l = m.layers - 1; l >= 0; l--) {
            final t = m.tile(l, x, y);
            if (!TileSet.isEmpty(t)) {
              v = t;
              break;
            }
          }
        } else if (sub == 3) {
          // タイルの通行（0 = 通れる）。ランダムダンジョンの敵・アイテム配置が使う
          v = host.tilePassable(x, y) ? 0 : 1;
        } else if (sub == 0 || sub == 1) {
          v = -1;
          for (final e in actors.entries) {
            if (e.value.x == x && e.value.y == y && !erased.contains(e.key)) {
              v = e.key;
              break;
            }
          }
        }
      }
    } else if (typ == 3 && a.length > 2) {
      switch (a[2]) {
        case 0:
          v = mapId;
        case 15:
          v = host.mapWidth;
        case 16:
          v = host.mapHeight;
        case 17:
          v = fr.ceid;
        default:
          v = 0;
      }
    } else if (typ == 4 && a.length > 3) {
      final p = pics[get(a[2], fr)];
      if (p != null) {
        switch (a[3]) {
          case 0:
            v = p.x.round();
          case 1:
            v = p.y.round();
          case 4:
            v = p.pattern;
          case 5:
            v = p.opacity.round();
          case 9:
            v = 1;
          default:
            v = 0;
        }
      }
    }
    set(tgt, _assign(get(tgt, fr), v, aop), fr);
  }

  void _db(WFrame fr, List<int> a, List<String> st) {
    if (a.length < 4) return;
    var t = get(a[0], fr), d = get(a[1], fr), f = get(a[2], fr);
    final word = a[3];
    final aop = (word >> 4) & 0x0f;
    final opt = (word >> 8) & 0xff;
    final db = _dbKind(opt & 0x0f);
    final rd = (opt >> 4) & 0x0f;
    // 名前での指定
    if (st.length > 1 && st[1].isNotEmpty) {
      final k = db.types.indexWhere((x) => x.name == st[1]);
      if (k >= 0) t = k;
    }
    if (t >= 0 && t < db.types.length) {
      final ty = db.types[t];
      if (st.length > 2 && st[2].isNotEmpty) {
        final k = ty.dataNames.indexOf(st[2]);
        if (k >= 0) d = k;
      }
      if (st.length > 3 && st[3].isNotEmpty) {
        final k = ty.fields.indexOf(st[3]);
        if (k >= 0) f = k;
      }
    }
    var val = a.length > 4 ? a[4] : 0;
    // 0x01: 代入先を「変数の値」で指定（ポインタ）
    if ((word & 0x01) != 0 && rd == 1) val = get(val, fr);
    // 特別な番号: データ -1 を読む = データ数、項目 -1 を読む = データ名、
    // データ -2 / 項目 -2 に書く = 初期化（読み込んだときの値に戻す）
    if (t >= 0 && t < db.types.length) {
      final ty = db.types[t];
      if (rd == 1 && d == -1) {
        set(val, _assign(get(val, fr), ty.count, aop), fr);
        return;
      }
      if (rd == 1 && f == -1 && d >= 0) {
        sets(val, ty.dataName(d), fr);
        return;
      }
      if (rd == 0 && (d == -2 || f == -2)) {
        if (d == -2) {
          // データ -2 はタイプ全体の初期化（ダンジョン生成が作業用の表を空にするのに使う）
          ty.resetAll();
        } else {
          ty.resetAt(d, -1);
        }
        return;
      }
    }
    if (rd == 1) {
      final x = dbGet(db, t, d, f);
      if (x is String) {
        sets(val, x, fr);
      } else {
        set(val, _assign(get(val, fr), _toInt(x), aop), fr);
      }
    } else if (rd == 0) {
      final cur = dbGet(db, t, d, f);
      if (cur is String) {
        dbSet(db, t, d, f, a.length > 4 ? gets(val, fr) : (st.isNotEmpty ? expand(st[0], fr) : ''));
      } else if (a.length > 4) {
        dbSet(db, t, d, f, _assign(_toInt(cur), get(val, fr), aop & 7));
      }
    }
  }

  void _call(WThread t, WFrame fr, List<int> a, List<String> st, int code) {
    if (a.isEmpty) return;
    var tgt = a[0];
    final cfg = a.length > 1 ? a[1] : 0;
    final nn = cfg & 0x0f, ns = (cfg >> 4) & 0x0f;
    final sflag = (cfg >> 12) & 0x0f;
    final hasRet = ((cfg >> 24) & 1) != 0;
    final nums = <int>[];
    for (var k = 0; k < nn && 2 + k < a.length; k++) {
      nums.add(get(a[2 + k], fr));
    }
    final svars = [for (var k = 0; k < ns && 2 + nn + k < a.length; k++) a[2 + nn + k]];
    final sts = [...st];
    int? cid;
    if (code == 300 || sts.length > ns) {
      final name = sts.isEmpty ? '' : expand(sts.removeAt(0), fr);
      cid = commonByName[name];
    } else {
      if (tgt >= 1000000) tgt = get(tgt, fr);
      if (tgt >= 500000 && tgt < 600000) cid = tgt - 500000;
      // 600100 + k = 呼び出し元のコモンから k 番目（相対指定）
      if (tgt >= 600000 && tgt < 700000 && fr.ceid >= 0) cid = fr.ceid + (tgt - 600100);
    }
    final ss = <String>[];
    var si = 0;
    for (var k = 0; k < ns; k++) {
      if ((sflag & (1 << k)) != 0) {
        ss.add(si < sts.length ? expand(sts[si++], fr) : '');
      } else {
        ss.add(k < svars.length ? gets(svars[k], fr) : '');
      }
    }
    final ret = hasRet && 2 + nn + ns < a.length ? a[2 + nn + ns] : -1;
    if (cid != null) {
      callCommon(t, cid, nums, ss, ret, evid: fr.evid);
      return;
    }
    // マップイベントの呼び出し
    final m = map;
    // -1 = このイベント（ダンジョンの出入口が自分のページ1を呼ぶ）
    if (m != null && tgt >= -1 && tgt < 500000) {
      final id = tgt == -1 ? fr.evid : tgt;
      for (final e in m.events) {
        if (e.id == id) {
          // 2つ目の引数はページ番号（0から）。世界地図のダンジョン入口は条件と関係なくページを選んで呼ぶ
          final p = cfg >= 0 && cfg < e.pages.length ? e.pages[cfg] : pageOf(e);
          if (p != null) t.frames.add(WFrame(p.cmds, evid: e.id));
          return;
        }
      }
    }
  }

  void _pic(WFrame fr, List<int> a, List<String> st) {
    if (a.length < 2) return;
    final opt = a[0];
    final op = opt & 0x0f, typ = opt & 0xf0;
    final n = get(a[1], fr);
    int at(int k, int def) {
      if (k >= a.length) return def;
      final v = get(a[k], fr);
      return v;
    }

    // op 3 は「ディレイリセット」（消去ではない）。ディレイは未対応なので何もしない
    if (op == 3) return;
    final time = at(2, 0);
    final ranged = ((opt >> 24) & 1) != 0;
    if (op == 2) {
      // 範囲指定: 消去は a[5] が終わりの番号
      final end = !ranged ? n : at(5, n);
      for (var k = n; k <= math.max(n, end); k++) {
        final p = pics[k];
        if (p == null) continue;
        if (time > 0) {
          p.fx = p.tx = p.x;
          p.fy = p.ty = p.y;
          p.fz = p.tz = p.zoom;
          p.fo = p.opacity;
          p.to = 0;
          p.moveLeft = p.moveTotal = time;
          p.erasing = true;
        } else {
          pics.remove(k);
        }
      }
      return;
    }
    final anchor = (opt >> 12) & 0x0f;
    final blend = (opt >> 8) & 0x0f;
    if (op == 0) {
      var name = st.isEmpty ? '' : st[0];
      if (typ == 0x10 || typ == 0x40) name = a.length > 11 ? gets(a[11], fr) : '';
      // 0x40 = ウィンドウ（画像を文字列変数で指定）。描き方は 0x30 と同じ
      final p = WPic(
        typ == 0x20 || typ == 0x30 ? '' : expand(name, fr).replaceAll('\\', '/'),
        typ == 0x40 ? 0x30 : typ,
        at(7, 0).toDouble(),
        at(8, 0).toDouble(),
        at(6, 255).toDouble(),
        at(9, 100).toDouble(),
        anchor,
        blend == 0x0f ? 0 : blend,
        math.max(1, at(3, 1)),
        math.max(1, at(4, 1)),
        at(5, 1),
      );
      if (typ == 0x20 || typ == 0x30) p.text = expand(name, fr);
      if (time > 0) {
        final o = p.opacity;
        p.fx = p.tx = p.x;
        p.fy = p.ty = p.y;
        p.fz = p.tz = p.zoom;
        p.fo = 0;
        p.to = o;
        p.opacity = 0;
        p.moveLeft = p.moveTotal = time;
      }
      pics[n] = p;
      if (ranged && a.length > 14) {
        final end = at(14, n);
        for (var k = n + 1; k <= end && k < n + 1000; k++) {
          pics[k] = p.copy();
        }
      }
      return;
    }
    if (op == 1) {
      final end = (ranged && a.length > 14) ? get(a[14], fr) : n;
      for (var k = n; k <= math.max(n, end); k++) {
        final p = pics[k];
        if (p == null) continue;
        final rel = ((opt >> 16) & 1) != 0;
        double nx = p.moveLeft > 0 ? p.tx : p.x, ny = p.moveLeft > 0 ? p.ty : p.y;
        double no = p.moveLeft > 0 ? p.to : p.opacity, nz = p.moveLeft > 0 ? p.tz : p.zoom;
        final vx = at(7, -1000000), vy = at(8, -1000000);
        if (vx != -1000000) nx = rel ? nx + vx : vx.toDouble();
        if (vy != -1000000) ny = rel ? ny + vy : vy.toDouble();
        final vo = at(6, -1000000);
        if (vo != -1000000) no = vo.toDouble();
        final vz = at(9, -1000000);
        if (vz != -1000000) nz = vz.toDouble();
        final vp = at(5, -1000000);
        if (vp != -1000000) p.pattern = vp;
        if (blend != 0x0f) p.blend = blend;
        if (time > 0) {
          p.fx = p.x;
          p.fy = p.y;
          p.fo = p.opacity;
          p.fz = p.zoom;
          p.tx = nx;
          p.ty = ny;
          p.to = no;
          p.tz = nz;
          p.moveLeft = p.moveTotal = time;
          p.erasing = false;
        } else {
          p.x = nx;
          p.y = ny;
          p.opacity = no;
          p.zoom = nz;
          p.moveLeft = 0;
        }
      }
    }
  }

  /// エフェクト（290）。ピクチャの自動パターン・位置ずれ・シェイクだけ
  void _effect(WFrame fr, List<int> a) {
    if (a.length < 7) return;
    final opt = a[0];
    final target = opt & 0x0f, ty = (opt >> 4) & 0x0f;
    int g(int v) => get(v, fr);
    if (target == 2 && ty == 1) {
      shakePower = 4;
      shakeSpeed = 4;
      shakeLeft = math.max(1, g(a[1]));
      return;
    }
    if (target != 0) return;
    final from = g(a[2]);
    var to = g(a[3]);
    if (to < from) to = from;
    for (var k = from; k <= to && k < from + 1000; k++) {
      final p = pics[k];
      if (p == null) continue;
      switch (ty) {
        case 2:
          p.shiftX = g(a[4]).toDouble();
          p.shiftY = g(a[5]).toDouble();
        case 3:
          p.shakePow = g(a[4]);
          p.shakeLeft = math.max(1, g(a[1]));
        case 8:
        case 9:
        case 10:
          p.autoMode = ty - 7;
          p.autoWait = math.max(1, g(a[1]));
          p.autoFrom = g(a[4]);
          p.autoTo = g(a[5]);
          p.autoStep = 1;
          p.autoCount = 0;
          p.pattern = p.autoFrom;
      }
    }
  }

  void _move(WFrame fr, List<int> a) {
    if (a.isEmpty) return;
    final who = a[0];
    if (who == -270925825) {
      if (a.length < 2) return;
      final row = get(a[1], fr);
      if (sdb.types.length > 7) {
        final t = sdb.types[7];
        if (row >= 0 && row < t.count) {
          pendingMap = (t.intAt(row, 0), t.intAt(row, 1), t.intAt(row, 2));
        }
      }
      return;
    }
    if (a.length < 5) return;
    var x = get(a[1], fr), y = get(a[2], fr);
    final mp = get(a[3], fr);
    if ((a[4] & 1) != 0) {
      x ~/= 2;
      y ~/= 2;
    }
    if (who == -1) {
      if (mp < 0 || mp == mapId) {
        hero.x = x;
        hero.y = y;
        hero.ox = hero.oy = 0;
      } else {
        pendingMap = (mp, x, y);
      }
      return;
    }
    // イベントの位置設定（同じマップ内だけ）。-2 = このイベント
    var id = who;
    if (id >= 1000000) id = get(id, fr);
    if (id == -2) id = fr.evid;
    final ac = id >= 0 ? actors[id] : null;
    if (ac != null) {
      if (id < 12) _note('位置設定 EV$id → ($x,$y) [CE${fr.ceid}:${fr.pc - 1}]');
      ac.x = x;
      ac.y = y;
      ac.ox = ac.oy = 0;
    }
  }
}

/// 文章の制御文字を取り除いて表示用にする
String plainText(String s) {
  var t = s;
  if (t.startsWith('@')) {
    final p = t.indexOf('\n');
    t = p < 0 ? '' : t.substring(p + 1);
  }
  t = t.replaceAll(RegExp(r'\\(c|f|font|i|E|ax|ay|m|space|-|r|img|A[+-]?)\[[^\]]*\]'), '');
  t = t.replaceAll(RegExp(r'\\E(?!\[)'), '');
  t = t.replaceAll(RegExp(r'<[CLR]>'), '');
  t = t.replaceAll(RegExp(r'\\[.^!|<>]'), '');
  t = t.replaceAll('\\\\', '\\');
  return t;
}
