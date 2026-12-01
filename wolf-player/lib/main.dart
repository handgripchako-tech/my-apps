// ウディタプレーヤー（試作4: イベント実行・音）
// ゲームの .wolf を展開せずに直接読み、マップ・イベント・ピクチャ・文章を動かす。
// 音・セーブ・キャラの移動命令はまだ。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'wolf_archive.dart';
import 'sjis.dart';
import 'wolf_data.dart';
import 'wolf_interp.dart';
import 'wolf_sound.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  runApp(const WolfApp());
}

class WolfApp extends StatelessWidget {
  const WolfApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'ウディタプレーヤー',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(colorSchemeSeed: const Color(0xFF7A4FD8), brightness: Brightness.dark, useMaterial3: true),
        home: const GameListPage(),
      );
}

Future<bool> ensureStoragePermission() async {
  if (await Permission.manageExternalStorage.isGranted) return true;
  final r = await Permission.manageExternalStorage.request();
  if (r.isGranted) return true;
  final s = await Permission.storage.request();
  return s.isGranted;
}

/// Data フォルダ（.wolf がある所）を探す
String? findDataDir(Directory d) {
  final data = Directory('${d.path}/Data');
  if (data.existsSync()) {
    final hasWolf = data.listSync().any((e) => e.path.toLowerCase().endsWith('.wolf')) ||
        Directory('${data.path}/BasicData').existsSync();
    if (hasWolf) return data.path;
  }
  // 古いゲームは Data フォルダが無く、Game.exe の隣に Data.wolf だけがある（ムルムル遺伝症 廻 など）
  if (File('${d.path}/Data.wolf').existsSync()) return d.path;
  return null;
}

class GameEntry {
  final String root, dataDir;
  GameEntry(this.root, this.dataDir);
  String get name => root.split('/').last;
}

class GameListPage extends StatefulWidget {
  const GameListPage({super.key});
  @override
  State<GameListPage> createState() => _GameListPageState();
}

class _GameListPageState extends State<GameListPage> {
  List<GameEntry> games = [];
  String status = '探しています…';
  final List<String> extra = [];

  @override
  void initState() {
    super.initState();
    _scan();
  }

  Future<void> _scan() async {
    if (!await ensureStoragePermission()) {
      setState(() => status = 'ファイルへのアクセスを許可してください');
      return;
    }
    final sp = await SharedPreferences.getInstance();
    extra
      ..clear()
      ..addAll(sp.getStringList('extraDirs') ?? []);
    final roots = ['/storage/emulated/0/Download', '/storage/emulated/0/WolfRPG', '/storage/emulated/0/Games', ...extra];
    final found = <GameEntry>[];
    final seen = <String>{};
    void check(Directory d, int depth) {
      try {
        final dd = findDataDir(d);
        if (dd != null) {
          if (seen.add(d.path)) found.add(GameEntry(d.path, dd));
          return;
        }
        if (depth <= 0) return;
        for (final e in d.listSync()) {
          if (e is Directory && !e.path.split('/').last.startsWith('.')) check(e, depth - 1);
        }
      } catch (_) {}
    }

    for (final r in roots) {
      final d = Directory(r);
      if (d.existsSync()) check(d, 3);
    }
    found.sort((a, b) => a.name.compareTo(b.name));
    setState(() {
      games = found;
      status = found.isEmpty ? 'ウディタのゲームが見つかりません。\nDownload フォルダにゲームのフォルダ（Game.exe と Data がある所）を置いてください。' : '';
    });
  }

  Future<void> _addDir() async {
    final c = TextEditingController(text: '/storage/emulated/0/');
    final p = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('探す場所を追加'),
        content: TextField(controller: c),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('やめる')),
          TextButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('追加')),
        ],
      ),
    );
    if (p == null || p.isEmpty) return;
    final sp = await SharedPreferences.getInstance();
    await sp.setStringList('extraDirs', {...extra, p}.toList());
    _scan();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('ウディタプレーヤー'),
          actions: [
            IconButton(onPressed: _addDir, icon: const Icon(Icons.create_new_folder_outlined), tooltip: '探す場所を追加'),
            IconButton(onPressed: _scan, icon: const Icon(Icons.refresh)),
          ],
        ),
        body: games.isEmpty
            ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(status, textAlign: TextAlign.center)))
            : ListView(
                children: [
                  for (final g in games)
                    ListTile(
                      leading: const Icon(Icons.videogame_asset),
                      title: Text(g.name),
                      subtitle: Text(g.root, style: const TextStyle(fontSize: 11)),
                      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => GamePage(entry: g))),
                    ),
                ],
              ),
      );
}

// ---------------------------------------------------------------------------
// ゲーム本体のデータ
class WolfGame {
  final GameEntry entry;
  late WolfFs fs;
  GameInfo info = GameInfo();
  WolfDb? sysDb, db, cdb;
  List<TileSet> tilesets = [];
  List<CommonEvent> commons = [];
  final Map<String, ui.Image?> _images = {};
  WolfGame(this.entry);

  Future<Uint8List?> read(String p) => fs.read(p);

  Future<void> load(void Function(String) log) async {
    log('アーカイブを開いています…');
    fs = await WolfFs.open(entry.dataDir);
    Future<Uint8List?> basic(String n) async => await read('BasicData/$n');
    final g = await basic('Game.dat');
    if (g != null) info = parseGameDat(g);
    CharSheet.framesPerDir = info.fivePat ? 6 : 3;
    log('データベースを読んでいます…');
    Future<WolfDb?> dbOf(String n) async {
      final a = await basic('$n.dat'), b = await basic('$n.project');
      if (a == null || b == null) return null;
      try {
        return WolfDb.parse(a, b);
      } catch (_) {
        return null;
      }
    }

    sysDb = await dbOf('SysDatabase');
    db = await dbOf('DataBase');
    cdb = await dbOf('CDataBase');
    final t = await basic('TileSetData.dat');
    if (t != null) tilesets = TileSet.parseAll(t);
    log('コモンイベントを読んでいます…');
    final c = await basic('CommonEvent.dat');
    if (c != null) {
      try {
        commons = parseCommonEvents(c);
      } catch (_) {}
    }
  }

  /// マップ設定（システムDB 0番）の一覧: (番号, 名前, ファイル)
  List<(int, String, String)> get mapList {
    final t = sysDb?.types.isNotEmpty == true ? sysDb!.types[0] : null;
    if (t == null) return [];
    final out = <(int, String, String)>[];
    for (var i = 0; i < t.count; i++) {
      final f = t.strAt(i, 0);
      if (f.isNotEmpty) out.add((i, t.dataName(i), f));
    }
    return out;
  }

  /// 初期位置（システムDB「位置設定リスト」の0番）
  (int, int, int)? get startPos {
    final ts = sysDb?.types;
    if (ts == null || ts.length < 8) return null;
    final t = ts[7];
    if (t.count == 0) return null;
    return (t.intAt(0, 0), t.intAt(0, 1), t.intAt(0, 2));
  }

  String get playerGraphic {
    final ts = sysDb?.types;
    if (ts == null || ts.length < 9) return '';
    final t = ts[8];
    for (var i = 1; i < t.count; i++) {
      final s = t.strAt(i, 0);
      if (s.isNotEmpty) return s;
    }
    return '';
  }

  Future<ui.Image?> image(String path) async {
    if (path.isEmpty) return null;
    if (_images.containsKey(path)) return _images[path];
    ui.Image? im;
    try {
      final b = await read(path);
      if (b != null) {
        final codec = await ui.instantiateImageCodec(b);
        im = (await codec.getNextFrame()).image;
      }
    } catch (_) {}
    _images[path] = im;
    return im;
  }

  /// 描画用: 読み込み済みなら画像を返す。まだなら読み込みを始めて null
  ui.Image? imageNow(String path, void Function() onLoaded) {
    if (path.isEmpty) return null;
    if (_images.containsKey(path)) return _images[path];
    if (_loading.add(path)) {
      image(path).then((im) {
        _loading.remove(path);
        if (im != null) onLoaded();
      });
    }
    return null;
  }

  final Set<String> _loading = {};

  Future<WolfMap?> loadMap(String file) async {
    final b = await read(file);
    if (b == null) return null;
    return WolfMap.parse(b);
  }
}

// ---------------------------------------------------------------------------
// キャラチップの切り出し（8方向/4方向、3〜6コマを画像の大きさから推定）
class CharSheet {
  /// 1方向のコマ数（3パターンなら3、5パターンなら6）。ゲームの設定から決める
  static int framesPerDir = 3;
  final ui.Image img;
  int cols = 3, rows = 4;
  late final double cw, ch;
  CharSheet(this.img) {
    final w = img.width.toDouble(), h = img.height.toDouble();
    final f = framesPerDir;
    // まずゲームの設定どおり（横 f 列=4方向 / 2f 列=8方向）で、コマの縦横比が自然なものを選ぶ
    var best = 1e9;
    for (final c in [f, f * 2]) {
      for (final r in [4, 8]) {
        final ratio = (w / c) / (h / r);
        final score = math.min((ratio - 0.62).abs(), (ratio - 1.0).abs()) + (c > f ? 0.03 : 0) + (r == 8 ? 0.05 : 0);
        if (ratio > 0.35 && ratio < 1.5 && score < best) {
          best = score;
          cols = c;
          rows = r;
        }
      }
    }
    if (best > 0.3) {
      // 合わないときは大きさから推定
      best = 1e9;
      for (final r in [4, 8]) {
        for (final c in [3, 5, 6, 9, 10, 12]) {
          final ratio = (w / c) / (h / r);
          final score = (ratio - 0.62).abs() + (r == 8 ? 0.02 : 0) + (c > 3 ? 0.01 * c : 0);
          if (ratio > 0.35 && ratio < 1.1 && score < best) {
            best = score;
            cols = c;
            rows = r;
          }
        }
      }
    }
    cw = w / cols;
    ch = h / rows;
  }

  /// 8方向を横2つに並べた形: 左半分が 下/左/右/上、右半分が 左下/右下/左上/右上
  bool get six => rows == 4 && cols == framesPerDir * 2;
  int get half => cols ~/ 2;

  /// 描くコマ番号。fixed >= 0 ならそのまま、そうでなければ歩きかどうかで選ぶ
  int frameFor(int fixed, bool moving, int anim, int stand) {
    if (fixed >= 0) return fixed;
    if (framesPerDir == 6 && cols >= 6) return moving ? 3 + const [1, 0, 1, 2][anim] : (stand < 0 ? 1 : stand);
    return moving ? const [1, 0, 1, 2][anim] : stand;
  }

  /// dir: 2下 4左 6右 8上（1/3/7/9 斜め）
  Rect src(int dir, int frame) {
    if (six) {
      final (half, row) = switch (dir) {
        4 => (0, 1),
        6 => (0, 2),
        8 => (0, 3),
        1 => (1, 0),
        3 => (1, 1),
        7 => (1, 2),
        9 => (1, 3),
        _ => (0, 0),
      };
      final f = frame.clamp(0, this.half - 1);
      return Rect.fromLTWH((half * this.half + f) * cw, row * ch, cw, ch);
    }
    final row = switch (dir) { 4 || 1 || 7 => 1, 6 || 3 || 9 => 2, 8 => 3, _ => 0 };
    final f = frame.clamp(0, cols - 1);
    return Rect.fromLTWH(f * cw, row * ch, cw, ch);
  }
}

// ---------------------------------------------------------------------------
class GamePage extends StatefulWidget {
  final GameEntry entry;
  const GamePage({super.key, required this.entry});
  @override
  State<GamePage> createState() => _GamePageState();
}

class _GamePageState extends State<GamePage> with SingleTickerProviderStateMixin implements WolfHost {
  late final WolfGame game = WolfGame(widget.entry);
  WolfRuntime? rt;
  String log = '';
  bool ready = false;
  String? error;

  // マップ
  WolfMap? map;
  TileSet? ts;
  ui.Image? baseImg;
  List<ui.Image?> autoImgs = [];
  int chip = 32;
  final Map<int, ui.Image> chunks = {};
  String mapName = '';
  bool loadingMap = false;
  final Map<String, CharSheet?> sheets = {};

  // プレイヤー（位置は実行側の hero が持つ）
  WActor get hero => rt!.hero;
  int get px => hero.x;
  set px(int v) => hero.x = v;
  int get py => hero.y;
  set py(int v) => hero.y = v;
  int get dir => hero.dir;
  set dir(int v) => hero.dir = v;
  double get offX => hero.ox * chip;
  set offX(double v) => hero.ox = v / chip;
  double get offY => hero.oy * chip;
  set offY(double v) => hero.oy = v / chip;
  int? holdDir;
  bool noclip = false;
  bool dash = false;
  bool holdOk = false, holdCancel = false;
  late final Ticker ticker;
  ui.Image? frozen;

  /// 枠なし選択肢の当たり判定（ゲーム座標）と、描いた画面の大きさ
  List<(int, Rect)> choiceRects = [];
  Size paintSize = Size.zero;

  /// 画面のタップ位置をゲーム座標（640x480）にする
  Offset toGame(Offset p) {
    final sc = math.min(paintSize.width / 640, paintSize.height / 480);
    if (sc <= 0) return p;
    final ox = (paintSize.width - 640 * sc) / 2, oy = (paintSize.height - 480 * sc) / 2;
    return Offset((p.dx - ox) / sc, (p.dy - oy) / sc);
  } // 画面切り替え用に止めた画面
  Duration _last = Duration.zero;
  double _acc = 0;
  bool showLog = false;
  int _dirHold = 0;

  @override
  void initState() {
    super.initState();
    SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    ticker = createTicker(_tick)..start();
    _load();
  }

  @override
  void dispose() {
    ticker.dispose();
    sound.dispose();
    if (_storeTimer?.isActive ?? false) {
      _storeTimer!.cancel();
      _writeStore();
    }
    SystemChrome.setPreferredOrientations([]);
    super.dispose();
  }

  // ---- WolfHost
  @override
  Future<String?> readText(String path) async {
    final b = await game.read(path);
    if (b == null) return null;
    try {
      return utf8.decode(b, allowMalformed: true);
    } catch (_) {
      return sjisDecode(b);
    }
  }

  @override
  int charInfo(int who, int field) {
    final cs = chip;
    if (who == -1) {
      switch (field) {
        case 0:
          return px;
        case 1:
          return py;
        case 2:
          return px * 2;
        case 3:
          return py * 2;
        case 5:
          return dir;
        case 6:
          return (px * cs + cs ~/ 2 - _camX).round();
        case 7:
          return (py * cs + cs - _camY).round();
      }
      return 0;
    }
    final a = rt?.actors[who];
    // 8 = 今のページ番号（イベントが無ければ -1。世界地図はこれで一覧の終わりを見る）
    if (field == 8) return a == null ? -1 : rt!.shadowOf(who); // 8 = 影グラフィック番号（ダンジョンのイベントの種類の目印）
    // 11 = 今のページ番号（1〜、無ければ 0）。敵のAIが「まだいるか」を見るのに使う
    if (field == 11) return a == null ? 0 : math.max(0, rt!.pageNo(who));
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
        return ((a.x + a.ox) * cs + cs ~/ 2 - _camX).round();
      case 7:
        return ((a.y + a.oy) * cs + cs - _camY).round();
      case 10:
        return a.id;
      case 17:
        return a.moving ? 1 : 0;
    }
    return 0;
  }

  @override
  bool tilePassable(int x, int y) => !_tileBlocked(x, y);

  late final WolfSound sound = WolfSound((p) => game.read(p));

  // ---- セーブの保存先（ゲームのフォルダの Save/wolfplayer.json）
  File get _storeFile => File('${widget.entry.root}/Save/wolfplayer.json');
  Timer? _storeTimer;

  Future<void> _loadStore(WolfRuntime r) async {
    try {
      final f = _storeFile;
      if (await f.exists()) {
        r.loadStore(jsonDecode(await f.readAsString()) as Map<String, dynamic>);
      }
    } catch (e) {
      r.log.add('セーブの読み込み失敗: $e');
    }
  }

  @override
  void storeChanged() {
    _storeTimer?.cancel();
    _storeTimer = Timer(const Duration(milliseconds: 500), _writeStore);
  }

  Future<void> _writeStore() async {
    final r = rt;
    if (r == null) return;
    try {
      final f = _storeFile;
      await f.parent.create(recursive: true);
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(jsonEncode(r.storeJson()), flush: true);
      await tmp.rename(f.path);
    } catch (e) {
      r.log.add('セーブの書き込み失敗: $e');
    }
  }

  @override
  void playSound(int kind, String file, int volume, int tempo, int loopMs) {
    sound.play(kind, file.replaceAll('\\', '/'), volume: volume <= 0 ? 100 : volume, tempo: tempo <= 0 ? 100 : tempo, loopMs: loopMs);
  }

  @override
  String charGraphic(int n) {
    final t = game.sysDb?.types;
    if (t == null || t.length < 9) return '';
    return t[8].strAt(n, 0);
  }

  @override
  int get mapWidth => map?.width ?? 0;
  @override
  int get mapHeight => map?.height ?? 0;

  double _camX = 0, _camY = 0;

  Future<void> _load() async {
    try {
      await game.load((s) => setState(() => log = s));
      final u = game.db, c = game.cdb, s = game.sysDb;
      if (u == null || c == null || s == null) throw 'データベースが読めません';
      final r = WolfRuntime(this, u, c, s, game.commons);
      await _loadStore(r);
      rt = r;
      final sp = game.startPos ?? (0, 0, 0);
      r.pendingMap = sp;
      setState(() => ready = true);
    } catch (e, st) {
      setState(() => error = '$e\n$st');
    }
  }

  Future<void> _openMapId(int id, int x, int y) async {
    final list = game.mapList;
    final m = list.where((e) => e.$1 == id).firstOrNull;
    if (m == null) {
      _toast('マップ $id がありません');
      return;
    }
    await _openMap(m, x < 0 ? null : x, y < 0 ? null : y);
  }

  Future<void> _openMap((int, String, String) m, int? x, int? y) async {
    final mp = await game.loadMap(m.$3.replaceAll('\\', '/'));
    if (mp == null) {
      _toast('マップが読めません: ${m.$3}');
      return;
    }
    final t = mp.tileset >= 0 && mp.tileset < game.tilesets.length ? game.tilesets[mp.tileset] : null;
    final b = t == null ? null : await game.image(t.base);
    final autos = <ui.Image?>[];
    if (t != null) {
      for (final a in t.autos) {
        autos.add(a.isEmpty ? null : await game.image(a));
      }
    }
    // イベントのグラフィックを先に読んでおく
    for (final e in mp.events) {
      for (final p in e.pages) {
        await _sheet(p.graphic);
      }
    }
    chunks.clear();
    setState(() {
      map = mp;
      ts = t;
      baseImg = b;
      autoImgs = autos;
      chip = b != null ? b.width ~/ 8 : 32;
      mapName = m.$2.isEmpty ? m.$3 : m.$2;
    });
    rt?.setMap(m.$1, mp);
    px = (x ?? mp.width ~/ 2).clamp(0, math.max(0, mp.width - 1));
    py = (y ?? mp.height ~/ 2).clamp(0, math.max(0, mp.height - 1));
    offX = offY = 0;
  }

  /// タイルセットを差し替える（241）
  Future<void> _setTileset(int id) async {
    if (id < 0 || id >= game.tilesets.length) return;
    final t = game.tilesets[id];
    final b = await game.image(t.base);
    final autos = <ui.Image?>[];
    for (final a in t.autos) {
      autos.add(a.isEmpty ? null : await game.image(a));
    }
    if (!mounted) return;
    chunks.clear();
    setState(() {
      ts = t;
      baseImg = b;
      autoImgs = autos;
      chip = b != null ? b.width ~/ 8 : 32;
    });
  }

  Future<CharSheet?> _sheet(String g) async {
    if (g.isEmpty) return null;
    final k = g.replaceAll('\\', '/');
    if (sheets.containsKey(k)) return sheets[k];
    final im = await game.image(k);
    final s = im == null ? null : CharSheet(im);
    sheets[k] = s;
    return s;
  }

  CharSheet? sheetNow(String g) {
    if (g.isEmpty) return null;
    final k = g.replaceAll('\\', '/');
    if (sheets.containsKey(k)) return sheets[k];
    sheets[k] = null;
    _sheet2(k);
    return null;
  }

  Future<void> _sheet2(String k) async {
    final im = await game.image(k);
    if (im != null && mounted) setState(() => sheets[k] = CharSheet(im));
  }

  void _toast(String s) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s), duration: const Duration(seconds: 2)));
  }

  // --- 通行判定（簡易）
  /// タイルだけの通行判定: いちばん上の（空でない）チップの設定で決める。
  /// 「主人公より上に表示」(0x10) と「下のレイヤーに依存」(0x200) のチップは下を見る。
  bool _tileBlocked(int x, int y) {
    final m = map;
    if (m == null) return true;
    if (x < 0 || y < 0 || x >= m.width || y >= m.height) return true;
    final t = ts;
    if (t == null || m.tiles == null) return false;
    for (var l = m.layers - 1; l >= 0; l--) {
      final v = m.tile(l, x, y);
      if (TileSet.isEmpty(v) || v == 0) continue; // 1xxxxx は空。チップ0（透明）も通行に関係しない（ランダムダンジョンが上のレイヤーに0を書く）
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
    if (x < 0 || y < 0 || x >= m.width || y >= m.height) return true;
    if (noclip) return false;
    if (_tileBlocked(x, y)) return true;
    final r = rt;
    if (r != null) {
      for (final e in m.events) {
        final a = r.actors[e.id];
        if (a == null || a.through || r.erased.contains(e.id)) continue;
        final p = r.pageOf(e);
        if (!WolfRuntime.covers(a, p, x, y)) continue;
        if (p != null && (a.graphic ?? p.graphic).isNotEmpty && p.trigger != 3) return true;
      }
    }
    return false;
  }

  /// 決定キー: 目の前（または足元）のイベントを調べる
  void _action() {
    final r = rt, m = map;
    if (r == null || m == null || r.busy) return;
    final fx = px + (dir == 4 ? -1 : dir == 6 ? 1 : 0);
    final fy = py + (dir == 8 ? -1 : dir == 2 ? 1 : 0);
    final spots = [(px, py), (fx, fy)];
    if (_isCounter(fx, fy)) spots.add((fx * 2 - px, fy * 2 - py));
    for (final (x, y) in spots) {
      for (final e in m.events) {
        final a = r.actors[e.id];
        if (a == null || r.erased.contains(e.id)) continue;
        final p = r.pageOf(e);
        if (!WolfRuntime.covers(a, p, x, y)) continue;
        if (p != null && p.trigger == 0 && p.cmds.length > 1) {
          r.startEvent(e, p);
          return;
        }
      }
    }
  }

  /// 触れたときに始まるイベント
  bool _touch(int x, int y) {
    final r = rt, m = map;
    if (r == null || m == null) return false;
    for (final e in m.events) {
      final a = r.actors[e.id];
      if (a == null || r.erased.contains(e.id)) continue;
      final p = r.pageOf(e);
      if (!WolfRuntime.covers(a, p, x, y)) continue;
      if (p != null && (p.trigger == 3 || p.trigger == 4) && p.cmds.length > 1) {
        r.startEvent(e, p);
        return true;
      }
    }
    return false;
  }

  void _tick(Duration el) {
    final dt = (el - _last).inMicroseconds / 1e6;
    _last = el;
    if (!ready) return;
    _acc += dt.clamp(0, 0.1);
    var n = 0;
    while (_acc >= 1 / 60 && n < 4) {
      _acc -= 1 / 60;
      n++;
      _logic();
    }
    if (n > 0) setState(() {});
  }

  void _logic() {
    final r = rt;
    if (r == null) return;
    if (loadingMap) return;
    r.heldDir = holdDir ?? 0;
    // 方向キーの押しっぱなし（メニューのカーソル用）
    if (holdDir != null) {
      _dirHold++;
      if (_dirHold > 18 && _dirHold % 6 == 0) r.press(dir: holdDir!);
    } else {
      _dirHold = 0;
    }
    r.heldOk = holdOk;
    r.heldCancel = holdCancel;
    // 主人公の移動（イベント中は止める。移動は実行側が進める）
    final h = r.hero;
    if (map != null && !h.moving && h.route == null && holdDir != null && (!r.busy || (r.heroCanMove && r.message == null && r.choices == null))) {
      final d = holdDir!;
      h.dir = d;
      h.step = dash ? 0.25 : 0.125;
      final nx = h.x + (d == 4 ? -1 : d == 6 ? 1 : 0);
      final ny = h.y + (d == 8 ? -1 : d == 2 ? 1 : 0);
      if (!_blocked(nx, ny)) {
        h.x = nx;
        h.y = ny;
        h.ox = -(nx - (nx - (d == 4 ? -1 : d == 6 ? 1 : 0))).toDouble();
        h.oy = -(ny - (ny - (d == 8 ? -1 : d == 2 ? 1 : 0))).toDouble();
      } else {
        _touch(nx, ny);
      }
    }
    r.update();
    if (r.heroLanded && !r.busy && r.hero.route == null && !r.hero.moving) {
      // 坂の階段のように、イベントで動かされて乗ったマスも触れたことにする
      r.heroLanded = false;
      _touch(r.hero.x, r.hero.y);
    }
    if (r.tilesChanged) {
      r.tilesChanged = false;
      chunks.clear();
    }
    final tr = r.tilesetReq;
    if (tr != null) {
      r.tilesetReq = null;
      _setTileset(tr);
    }
    final pm = r.pendingMap;
    if (pm != null && !loadingMap) {
      loadingMap = true;
      _openMapId(pm.$1, pm.$2, pm.$3).whenComplete(() {
        loadingMap = false;
        r.mapLoaded();
      });
    }
    if (r.ended) {
      r.ended = false;
      if (r.toTitle) {
        r.toTitle = false;
        _toast('タイトルへ戻ります');
        _restart();
      } else {
        _toast('ゲームが終了しました');
        Navigator.pop(context);
      }
    }
  }

  void _restart() {
    final u = game.db, c = game.cdb, s = game.sysDb;
    if (u == null || c == null || s == null) return;
    sound.stopAll();
    // DB は書き換わっているので読み直す
    setState(() => ready = false);
    final flush = (_storeTimer?.isActive ?? false) ? _writeStore() : Future.value();
    _storeTimer?.cancel();
    flush.then((_) => game.load((x) => setState(() => log = x))).then((_) async {
      final r = WolfRuntime(this, game.db!, game.cdb!, game.sysDb!, game.commons);
      await _loadStore(r);
      r.pendingMap = game.startPos ?? (0, 0, 0);
      setState(() {
        rt = r;
        ready = true;
      });
    });
  }

  void _ok(bool down) {
    final r = rt;
    holdOk = down;
    if (!down || r == null) return;
    if (r.message != null) {
      r.closeMessage();
      return;
    }
    if (r.choices != null) {
      r.choose(r.choiceIdx);
      return;
    }
    r.press(ok: true);
    if (!r.busy) _action();
  }

  void _cancel(bool down) {
    final r = rt;
    holdCancel = down;
    if (!down || r == null) return;
    if (r.choices != null && r.choiceCancel != 1) {
      r.choose(-1);
      return;
    }
    r.press(cancel: true);
  }

  // --- 描画用: 16x16 タイルのかたまりを画像にしてためておく
  static const chunkTiles = 16;
  /// upper: 「主人公より上に表示」のチップだけを描いたもの
  ui.Image? chunk(int cx, int cy, {bool upper = false}) {
    final key = cx * 100000 + cy + (upper ? 50000 : 0);
    final c = chunks[key];
    if (c != null) return c;
    final m = map, b = baseImg;
    if (m == null || m.tiles == null) return null;
    final rec = ui.PictureRecorder();
    final cv = Canvas(rec);
    final p = Paint()..filterQuality = FilterQuality.none;
    final cs = chip.toDouble(), hs = cs / 2;
    for (var l = 0; l < m.layers; l++) {
      for (var tx = 0; tx < chunkTiles; tx++) {
        for (var ty = 0; ty < chunkTiles; ty++) {
          final x = cx * chunkTiles + tx, y = cy * chunkTiles + ty;
          if (x >= m.width || y >= m.height) continue;
          final v = m.tile(l, x, y);
          if (TileSet.isEmpty(v)) continue;
          final tsx = ts;
          final up = tsx != null && (tsx.flagOf(v) & 0x110) != 0; // カウンターも主人公の上に描く（本物で確認）
          if (up != upper) continue;
          final dx = tx * cs, dy = ty * cs;
          if (v >= 100000) {
            final ai = v ~/ 100000 - 2; // 2xxxxx が1枚目
            final a = ai < autoImgs.length ? autoImgs[ai] : null;
            if (a == null) continue;
            final q = v % 100000;
            final ds = [q ~/ 1000 % 10, q ~/ 100 % 10, q ~/ 10 % 10, q % 10];
            const qx = [0, 1, 0, 1], qy = [0, 0, 1, 1];
            for (var k = 0; k < 4; k++) {
              final s = Rect.fromLTWH(qx[k] * hs, ds[k] * cs + qy[k] * hs, hs, hs);
              cv.drawImageRect(a, s, Rect.fromLTWH(dx + qx[k] * hs, dy + qy[k] * hs, hs, hs), p);
            }
          } else if (v >= 0 && b != null) {
            final s = Rect.fromLTWH((v % 8) * cs, (v ~/ 8) * cs, cs, cs);
            cv.drawImageRect(b, s, Rect.fromLTWH(dx, dy, cs, cs), p);
          }
        }
      }
    }
    final img = rec.endRecording().toImageSync(chunkTiles * chip, chunkTiles * chip);
    chunks[key] = img;
    return img;
  }

  Future<void> _mapMenu() async {
    final list = game.mapList;
    final q = ValueNotifier('');
    final sel = await showModalBottomSheet<(int, String, String)>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SizedBox(
        height: MediaQuery.of(ctx).size.height * 0.9,
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.all(8),
            child: TextField(
              decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'マップ名で絞り込み'),
              onChanged: (s) => q.value = s,
            ),
          ),
          Expanded(
            child: ValueListenableBuilder<String>(
              valueListenable: q,
              builder: (_, s, __) {
                final f = list.where((m) => s.isEmpty || m.$2.contains(s) || m.$3.contains(s)).toList();
                return ListView.builder(
                  itemCount: f.length,
                  itemBuilder: (_, i) => ListTile(
                    dense: true,
                    title: Text('${f[i].$1}: ${f[i].$2}'),
                    subtitle: Text(f[i].$3, style: const TextStyle(fontSize: 11)),
                    onTap: () => Navigator.pop(ctx, f[i]),
                  ),
                );
              },
            ),
          ),
        ]),
      ),
    );
    if (sel != null) rt?.pendingMap = (sel.$1, -1, -1);
  }

  void _info() {
    final r = rt;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(game.info.title.isEmpty ? widget.entry.name : game.info.title),
        content: SingleChildScrollView(
          child: SelectableText([
            if (game.info.version.isNotEmpty) game.info.version,
            'アーカイブ: ${game.fs.archives.length}個（暗号 ${game.fs.archives.map((a) => '0x${a.cryptVersion.toRadixString(16)}').toSet().join(',')}）',
            'マップ: ${game.mapList.length} / コモンイベント: ${game.commons.length}',
            '現在: $mapName (${r?.mapId}) ($px,$py)',
            'ピクチャ: ${r?.pics.length ?? 0}',
            if (r != null) '画面: 色調${r.tone.toStringAsFixed(0)} スクロール(${r.scrollX},${r.scrollY}) 地図${baseImg == null ? 'なし' : 'あり'} 主人公(${r.hero.x},${r.hero.y})',
            if (r != null) 'ピクチャ一覧: ${(r.pics.keys.toList()..sort()).take(20).map((k) => '$k:${r.pics[k]!.file.split('/').last} ${r.pics[k]!.opacity.toStringAsFixed(0)}').join(' / ')}',
            if (r != null) '変数: 1000129=${r.get(1000129, null)} 1000130=${r.get(1000130, null)} 2100188=${r.get(2100188, null)} 2100120=${r.get(2100120, null)}',
            if (r != null) '足跡: ${r.trace.reversed.take(18).join(' / ')}',
            '場所: ${game.fs.dataDir}（${game.fs.seen}件）',
            for (final e in game.fs.errors) '開けない: $e',
            '書庫: ${game.fs.archives.map((a) => '${a.filePath.split('/').last}(${a.entries.length})').join(' ')}',
            '',
            'セーブ: ${r?.slots.length ?? 0}件（Save/wolfplayer.json）',
            '',
            '--- 記録（最後の30件）',
            ...?r?.log.reversed.take(30),
          ].join('\n')),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('閉じる'))],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (error != null) {
      return Scaffold(appBar: AppBar(title: const Text('エラー')), body: SingleChildScrollView(padding: const EdgeInsets.all(12), child: SelectableText(error!)));
    }
    if (!ready) {
      return Scaffold(body: Center(child: Column(mainAxisSize: MainAxisSize.min, children: [const CircularProgressIndicator(), const SizedBox(height: 16), Text(log)])));
    }
    final r = rt!;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(children: [
        Positioned.fill(child: CustomPaint(painter: _MapPainter(this))),
        if (r.message != null && r.customMsg && r.choices == null)
          Positioned.fill(child: GestureDetector(behavior: HitTestBehavior.translucent, onTap: () => r.closeMessage())),
        if (r.message != null && !r.customMsg)
          Positioned(
            left: 0,
            right: 0,
            bottom: 8,
            child: Center(
              child: GestureDetector(
                onTap: () => r.closeMessage(),
                child: Container(
                  width: 560,
                  constraints: const BoxConstraints(minHeight: 110),
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
                  decoration: BoxDecoration(
                    color: const Color(0xDD10143A),
                    border: Border.all(color: Colors.white70, width: 2),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(plainText(r.message!), style: const TextStyle(fontSize: 18, height: 1.4, color: Colors.white)),
                ),
              ),
            ),
          ),
        if (r.choices != null && r.customMsg)
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTapUp: (d) {
                final g = toGame(d.localPosition);
                for (final (k, rc) in choiceRects) {
                  if (rc.contains(g)) {
                    if (r.choiceIdx == k) {
                      r.choose(k);
                    } else {
                      setState(() => r.choiceIdx = k);
                    }
                    return;
                  }
                }
              },
            ),
          ),
        if (r.choices != null && !r.customMsg)
          Positioned.fill(
            child: Center(
              child: Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xEE10143A),
                  border: Border.all(color: Colors.white70, width: 2),
                  borderRadius: BorderRadius.circular(8),
                ),
                constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.8),
                child: SingleChildScrollView(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    for (var i = 0; i < r.choices!.length; i++)
                      if (plainText(r.choices![i]).trim().isNotEmpty)
                        InkWell(
                          onTap: () => r.choose(i),
                          child: Container(
                            color: i == r.choiceIdx ? Colors.white24 : null,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 6),
                              child: Text(plainText(r.choices![i]), style: const TextStyle(fontSize: 17)),
                            ),
                          ),
                        ),
                  ]),
                ),
              ),
            ),
          ),
        Positioned(
          top: 8,
          left: 8,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            color: Colors.black38,
            child: Text('$mapName  ($px,$py)${rt?.status ?? ''}${loadingMap ? ' 読込中' : ''}', style: const TextStyle(fontSize: 11, color: Colors.white70)),
          ),
        ),
        Positioned(
          top: 4,
          right: 4,
          child: Row(children: [
            _btn(Icons.map, 'マップ', _mapMenu),
            _btn(noclip ? Icons.blur_on : Icons.blur_off, noclip ? 'すり抜けON' : 'すり抜け', () => setState(() => noclip = !noclip)),
            _btn(Icons.info_outline, '情報', _info),
            _btn(Icons.close, '終了', () => Navigator.pop(context)),
          ]),
        ),
        Positioned(left: 24, bottom: 24, child: _DPad(onDir: (d) {
          holdDir = d;
          final r = rt;
          if (d != null && r != null && r.choices != null && (d == 8 || d == 2)) {
            final n = r.choices!.length;
            var k = r.choiceIdx;
            for (var t = 0; t < n; t++) {
              k = (k + (d == 2 ? 1 : -1) + n) % n;
              if (plainText(r.choices![k]).trim().isNotEmpty) break;
            }
            setState(() => r.choiceIdx = k);
            return;
          }
          if (d != null) r?.press(dir: d);
        })),
        Positioned(right: 24, bottom: 110, child: _key('決定', 40, holdOk, _ok)),
        Positioned(right: 110, bottom: 40, child: _key('攻撃\nキャンセル', 34, holdCancel, _cancel)),
        Positioned(right: 24, bottom: 24, child: _key('ダッシュ', 26, dash, (d) => setState(() => dash = d))),
        // ゲーム独自のキー（キー設定の枠）
        Positioned(
          right: 8,
          top: 44,
          child: Row(children: [
            for (final (slot, name) in const [(3, 'メニュー'), (2, 'サブ技'), (4, 'L1 ◀'), (5, 'R1 ▶'), (6, 'L2'), (7, 'R2'), (8, 'スタート'), (9, 'セレクト')])
              Padding(padding: const EdgeInsets.only(left: 4), child: _slotKey(slot, name)),
          ]),
        ),
      ]),
    );
  }

  final Set<int> _slots = {};
  Widget _slotKey(int slot, String name) {
    void f(bool d) {
      final r = rt;
      setState(() => d ? _slots.add(slot) : _slots.remove(slot));
      if (r == null) return;
      if (slot == 2) {
        r.heldSub = d;
        if (d) r.press(sub: true);
      } else if (d) {
        r.heldSlots.add(slot);
      } else {
        r.heldSlots.remove(slot);
      }
    }

    final on = _slots.contains(slot);
    return GestureDetector(
      onTapDown: (_) => f(true),
      onTapUp: (_) => f(false),
      onTapCancel: () => f(false),
      child: Container(
        width: 58,
        padding: const EdgeInsets.symmetric(vertical: 6),
        decoration: BoxDecoration(color: on ? Colors.white38 : Colors.white12, borderRadius: BorderRadius.circular(6)),
        child: Text(name, textAlign: TextAlign.center, style: const TextStyle(fontSize: 10, color: Colors.white)),
      ),
    );
  }

  Widget _key(String t, double r, bool on, void Function(bool) f) => GestureDetector(
        onTapDown: (_) => f(true),
        onTapUp: (_) => f(false),
        onTapCancel: () => f(false),
        child: CircleAvatar(
          radius: r,
          backgroundColor: on ? Colors.white38 : Colors.white24,
          child: Text(t, textAlign: TextAlign.center, style: TextStyle(fontSize: r < 30 ? 10 : 13, color: Colors.white)),
        ),
      );

  Widget _btn(IconData i, String t, VoidCallback f) => Padding(
        padding: const EdgeInsets.only(left: 4),
        child: Material(
          color: Colors.black38,
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            onTap: f,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Row(children: [Icon(i, size: 16), const SizedBox(width: 4), Text(t, style: const TextStyle(fontSize: 11))]),
            ),
          ),
        ),
      );
}

class _MapPainter extends CustomPainter {
  final _GamePageState s;
  _MapPainter(this.s);

  @override
  void paint(Canvas canvas, Size size) {
    final r = s.rt;
    if (r != null && r.freezeReq && s.frozen == null && size.width > 0 && size.height > 0) {
      // 切り替え前の画面を絵として残す
      final rec = ui.PictureRecorder();
      _scene(Canvas(rec), size);
      s.frozen = rec.endRecording().toImageSync(size.width.ceil(), size.height.ceil());
    }
    if (r == null || !r.freezeReq) s.frozen = null;
    _scene(canvas, size);
    final fz = s.frozen;
    if (fz != null && r != null) {
      final a = r.freezeAlpha;
      if (a > 0) canvas.drawImage(fz, Offset.zero, Paint()..color = Color.fromRGBO(255, 255, 255, a));
    }
  }

  void _scene(Canvas canvas, Size size) {
    s.paintSize = size;
    final m = s.map;
    final r = s.rt;
    const vw = 640.0, vh = 480.0;
    final scale = math.min(size.width / vw, size.height / vh);
    final ox = (size.width - vw * scale) / 2, oy = (size.height - vh * scale) / 2;
    canvas.save();
    canvas.translate(ox, oy);
    canvas.scale(scale);
    canvas.clipRect(const Rect.fromLTWH(0, 0, vw, vh));
    final p = Paint()..filterQuality = FilterQuality.none;
    if (m != null && !s.loadingMap) {
      final cs = s.chip.toDouble();
      // カメラ（プレイヤー中心、端で止める）
      final pxp = s.px * cs + s.offX + cs / 2, pyp = s.py * cs + s.offY + cs / 2;
      final mw = m.width * cs, mh = m.height * cs;
      var camX = pxp - vw / 2, camY = pyp - vh / 2;
      camX = mw <= vw ? (mw - vw) / 2 : camX.clamp(0.0, mw - vw).toDouble();
      camY = mh <= vh ? (mh - vh) / 2 : camY.clamp(0.0, mh - vh).toDouble();
      camX += r?.scrollX ?? 0;
      camY += r?.scrollY ?? 0;
      s._camX = camX;
      s._camY = camY;
      canvas.save();
      canvas.translate(-camX + (r?.shakeX ?? 0), -camY + (r?.shakeY ?? 0));
      final chunkPx = _GamePageState.chunkTiles * cs;
      final c0x = (camX / chunkPx).floor(), c1x = ((camX + vw) / chunkPx).floor();
      final c0y = (camY / chunkPx).floor(), c1y = ((camY + vh) / chunkPx).floor();
      for (var cx = math.max(0, c0x); cx <= c1x; cx++) {
        for (var cy = math.max(0, c0y); cy <= c1y; cy++) {
          final img = s.chunk(cx, cy);
          if (img != null) canvas.drawImage(img, Offset(cx * chunkPx, cy * chunkPx), p);
        }
      }
      // キャラ（y順）
      final items = <(double, void Function())>[];
      if (r != null) {
        for (final e in m.events) {
          if (r.erased.contains(e.id)) continue;
          final pg = r.pageOf(e);
          final a = r.actors[e.id];
          if (pg == null || a == null) continue;
          final gfx = a.graphic ?? pg.graphic;
          if (gfx.isEmpty) continue;
          final sh = s.sheetNow(gfx);
          if (sh == null) continue;
          final ex = (a.x + a.ox) * cs, ey = (a.y + a.oy) * cs;
          final fr = sh.frameFor(a.pattern, a.walking, a.anim, pg.frame);
          final d = a.dir;
          final op = (a.opacity * pg.opacity / 255) / 255;
          items.add((a.y + a.oy, () {
            final src = sh.src(d, fr);
            final dst = Rect.fromLTWH(ex + cs / 2 - sh.cw / 2, ey + cs - sh.ch, sh.cw, sh.ch);
            canvas.drawImageRect(sh.img, src, dst, p..color = Color.fromRGBO(255, 255, 255, op.clamp(0.0, 1.0)));
          }));
        }
        final h = r.hero;
        final pl = s.sheetNow(h.graphic ?? (r.heroGraphic.isNotEmpty ? r.heroGraphic : (r.strs[9900010] ?? '')));
        if (pl != null) {
          final f = pl.frameFor(h.pattern, h.walking, h.anim, 1);
          items.add((h.y + h.oy, () {
            final src = pl.src(h.dir, f);
            final dst = Rect.fromLTWH(pxp - pl.cw / 2, pyp + cs / 2 - pl.ch, pl.cw, pl.ch);
            canvas.drawImageRect(pl.img, src, dst, p..color = Color.fromRGBO(255, 255, 255, (h.opacity / 255).clamp(0.0, 1.0)));
          }));
        }
      }
      items.sort((a, b) => a.$1.compareTo(b.$1));
      for (final it in items) {
        it.$2();
      }
      for (var cx = math.max(0, c0x); cx <= c1x; cx++) {
        for (var cy = math.max(0, c0y); cy <= c1y; cy++) {
          final img = s.chunk(cx, cy, upper: true);
          if (img != null) canvas.drawImage(img, Offset(cx * chunkPx, cy * chunkPx), Paint()..filterQuality = FilterQuality.none);
        }
      }
      canvas.restore();
    }
    // 画面の色（暗くする方向だけ。マップとキャラにだけかける）
    if (r != null && r.tone < 100) {
      final a = (1 - r.tone / 100).clamp(0.0, 1.0);
      canvas.drawRect(const Rect.fromLTWH(0, 0, vw, vh), Paint()..color = Color.fromRGBO(0, 0, 0, a));
    }
    // ピクチャ
    if (r != null) {
      final keys = r.pics.keys.toList()..sort();
      for (final k in keys) {
        _drawPic(canvas, r.pics[k]!);
      }
    }
    // 枠をゲームが描く作りのときは、文章の文字だけを本物と同じ位置に描く
    if (r != null && r.message != null && r.customMsg) {
      final tp = TextPainter(
        text: TextSpan(
          text: plainText(r.message!),
          style: const TextStyle(fontSize: 20, height: 1.4, letterSpacing: 1.5, color: Color(0xFFFFF6DC), shadows: [Shadow(offset: Offset(1, 1), color: Colors.black87)]),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: 490);
      // 文章の位置はゲームが決める（システム変数1, 2。9999 は既定の位置）
      var mx = r.vars[9000001] ?? 130, my = r.vars[9000002] ?? 386;
      if (mx == 9999) mx = 130;
      if (my == 9999) my = 386;
      tp.paint(canvas, Offset(mx + 6.0, my - 2.0));
      // 送りの印（本物は画面下の中央に赤い下向きの三角）
      if (r.choices == null && (r.frameNo ~/ 20) % 2 == 0) {
        final path = Path()
          ..moveTo(312, 464)
          ..lineTo(328, 464)
          ..lineTo(320, 472)
          ..close();
        canvas.drawPath(path, Paint()..color = const Color(0xFFE05060));
      }
    }
    // ゲームが枠を描く作りのときの選択肢（本物は枠なしの文字と赤い三角のカーソル）
    s.choiceRects = [];
    if (r != null && r.choices != null && r.customMsg) {
      const st = TextStyle(fontSize: 18, height: 1.0, letterSpacing: 1, color: Color(0xFFFFF6DC), shadows: [Shadow(offset: Offset(1, 1), color: Colors.black87)]);
      final items = <(int, TextPainter)>[];
      for (var k = 0; k < r.choices!.length; k++) {
        final t = plainText(r.choices![k]);
        if (t.trim().isEmpty) continue;
        items.add((k, TextPainter(text: TextSpan(text: t, style: st), textDirection: TextDirection.ltr)..layout()));
      }
      const lh = 26.0;
      var w = 0.0;
      for (final (_, tp) in items) {
        w = math.max(w, tp.width);
      }
      final cx = r.vars[9000003] ?? -1, cy = r.vars[9000004] ?? -1;
      final x0 = cx < 0 || cx == 9999 ? (640 - w) / 2 : cx.toDouble();
      final y0 = cy < 0 || cy == 9999 ? (480 - items.length * lh) / 2 : cy.toDouble();
      for (var n = 0; n < items.length; n++) {
        final (k, tp) = items[n];
        final y = y0 + n * lh;
        tp.paint(canvas, Offset(x0, y + (lh - tp.height) / 2));
        s.choiceRects.add((k, Rect.fromLTWH(x0 - 24, y, w + 48, lh)));
        if (k == r.choiceIdx) {
          final cyy = y + lh / 2;
          final path = Path()
            ..moveTo(x0 - 16, cyy - 6)
            ..lineTo(x0 - 8, cyy)
            ..lineTo(x0 - 16, cyy + 6)
            ..close();
          canvas.drawPath(path, Paint()..color = const Color(0xFFE05060));
        }
      }
    }
    canvas.restore();
  }

  void _drawPic(Canvas canvas, WPic pc) {
    final op = (pc.opacity / 255).clamp(0.0, 1.0);
    if (op <= 0) return;
    final z = pc.zoom / 100;
    final paint = Paint()
      ..filterQuality = FilterQuality.medium
      ..color = Color.fromRGBO(255, 255, 255, op);
    if (pc.blend == 1) paint.blendMode = BlendMode.plus;
    if (pc.blend == 2) paint.blendMode = BlendMode.difference;
    if (pc.blend == 3) paint.blendMode = BlendMode.multiply;
    if (pc.type == 0x20) {
      _drawText(canvas, pc, op, z);
      return;
    }
    if (pc.type == 0x30) {
      // ウィンドウ型: 画像を3×3に分けて、指定の大きさに引き伸ばす
      final f = pc.file.isNotEmpty ? pc.file : pc.text;
      final wi = s.game.imageNow(f, () => s.setState(() {}));
      if (wi == null) return;
      final w = pc.divW * z, h = pc.divH * z;
      var (dx, dy) = _anchor(pc, w, h);
      dx += pc.shiftX;
      dy += pc.shiftY;
      final cw = wi.width / 3, ch = wi.height / 3;
      if (w < cw * 2 || h < ch * 2) {
        canvas.drawImageRect(wi, Rect.fromLTWH(0, 0, wi.width.toDouble(), wi.height.toDouble()), Rect.fromLTWH(dx, dy, w, h), paint);
      } else {
        canvas.drawImageNine(wi, Rect.fromLTWH(cw, ch, cw, ch), Rect.fromLTWH(dx, dy, w, h), paint);
      }
      return;
    }
    final img = s.game.imageNow(pc.file, () => s.setState(() {}));
    if (img == null) return;
    final cw = img.width / pc.divW, ch = img.height / pc.divH;
    final pat = math.max(0, pc.pattern - 1) % (pc.divW * pc.divH);
    final src = Rect.fromLTWH((pat % pc.divW) * cw, (pat ~/ pc.divW) * ch, cw, ch);
    final w = cw * z, h = ch * z;
    var (dx, dy) = _anchor(pc, w, h);
    dx += pc.shiftX;
    dy += pc.shiftY;
    if (pc.shakeLeft > 0) dx += math.sin(pc.shakeLeft * 1.3) * pc.shakePow * 2;
    canvas.drawImageRect(img, src, Rect.fromLTWH(dx, dy, w, h), paint);
  }

  (double, double) _anchor(WPic pc, double w, double h) {
    switch (pc.anchor) {
      case 1:
        return (pc.x - w / 2, pc.y - h / 2);
      case 2:
        return (pc.x, pc.y - h);
      case 3:
        return (pc.x - w, pc.y);
      case 4:
        return (pc.x - w, pc.y - h);
    }
    return (pc.x, pc.y);
  }

  void _drawText(Canvas canvas, WPic pc, double op, double z) {
    final raw = pc.text;
    var size = 18.0;
    final fm = RegExp(r'\\f\[(\d+)\]').firstMatch(raw);
    if (fm != null) size = double.tryParse(fm.group(1)!) ?? size;
    final center = raw.contains('<C>');
    final style = TextStyle(fontSize: size * z, color: Color.fromRGBO(255, 255, 255, op), height: 1.25, shadows: const [Shadow(blurRadius: 2, color: Colors.black)]);
    // \ax[n]: 続きを x=n の位置に描く（<R> があれば n で右寄せ）
    if (raw.contains(r'\ax[') && !raw.contains('\n')) {
      final parts = raw.split(RegExp(r'(?=\\ax\[)'));
      final (bx, by) = _anchor(pc, 0, 0);
      for (final seg in parts) {
        var x = 0.0;
        final m = RegExp(r'^\\ax\[(-?\d+)\]').firstMatch(seg);
        if (m != null) x = double.parse(m.group(1)!) * z;
        final tp = TextPainter(text: TextSpan(text: plainText(seg), style: style), textDirection: TextDirection.ltr)..layout();
        if (seg.contains('<R>')) x -= tp.width;
        tp.paint(canvas, Offset(bx + x, by));
      }
      return;
    }
    final tp = TextPainter(
      text: TextSpan(
        text: plainText(raw),
        style: TextStyle(fontSize: size * z, color: Color.fromRGBO(255, 255, 255, op), height: 1.25, shadows: const [Shadow(blurRadius: 2, color: Colors.black)]),
      ),
      textAlign: center ? TextAlign.center : TextAlign.left,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: 640);
    final (dx, dy) = _anchor(pc, tp.width, tp.height);
    tp.paint(canvas, Offset(dx, dy));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}

class _DPad extends StatefulWidget {
  final void Function(int?) onDir;
  const _DPad({required this.onDir});
  @override
  State<_DPad> createState() => _DPadState();
}

class _DPadState extends State<_DPad> {
  int? cur;
  static const size = 150.0;

  void _at(Offset p) {
    final dx = p.dx - size / 2, dy = p.dy - size / 2;
    int? d;
    if (dx * dx + dy * dy > 15 * 15) {
      d = dx.abs() > dy.abs() ? (dx < 0 ? 4 : 6) : (dy < 0 ? 8 : 2);
    }
    if (d != cur) {
      setState(() => cur = d);
      widget.onDir(d);
    }
  }

  void _end() {
    setState(() => cur = null);
    widget.onDir(null);
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
        onPanStart: (d) => _at(d.localPosition),
        onPanUpdate: (d) => _at(d.localPosition),
        onPanEnd: (_) => _end(),
        onPanCancel: _end,
        onTapDown: (d) => _at(d.localPosition),
        onTapUp: (_) => _end(),
        child: Container(
          width: size,
          height: size,
          decoration: const BoxDecoration(shape: BoxShape.circle, color: Colors.white12),
          child: Stack(children: [
            for (final (d, a, al) in const [
              (8, Icons.keyboard_arrow_up, Alignment.topCenter),
              (2, Icons.keyboard_arrow_down, Alignment.bottomCenter),
              (4, Icons.keyboard_arrow_left, Alignment.centerLeft),
              (6, Icons.keyboard_arrow_right, Alignment.centerRight),
            ])
              Align(alignment: al, child: Icon(a, size: 48, color: cur == d ? Colors.white : Colors.white54)),
          ]),
        ),
      );
}
