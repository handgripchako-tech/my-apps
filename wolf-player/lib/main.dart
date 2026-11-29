// ウディタプレーヤー（試作1: マップ表示と歩行）
// ゲームの .wolf を展開せずに直接読み、マップを描いて歩けるようにする。
// イベント（コモンイベント）の実行はまだ。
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
import 'wolf_data.dart';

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

  Future<WolfMap?> loadMap(String file) async {
    final b = await read(file);
    if (b == null) return null;
    return WolfMap.parse(b);
  }
}

// ---------------------------------------------------------------------------
// キャラチップの切り出し（8方向/4方向、3〜6コマを画像の大きさから推定）
class CharSheet {
  final ui.Image img;
  int cols = 3, rows = 4;
  late final double cw, ch;
  CharSheet(this.img) {
    final w = img.width.toDouble(), h = img.height.toDouble();
    var best = 1e9;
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
    cw = w / cols;
    ch = h / rows;
  }

  /// dir: 2下 4左 6右 8上、frame: 0..2
  Rect src(int dir, int frame) {
    final row = switch (dir) { 4 => 1, 6 => 2, 8 => 3, _ => 0 };
    final f = frame.clamp(0, 2);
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

class _GamePageState extends State<GamePage> with SingleTickerProviderStateMixin {
  late final WolfGame game = WolfGame(widget.entry);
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
  List<(MapEvent, CharSheet?)> evSprites = [];

  // プレイヤー
  CharSheet? player;
  int px = 0, py = 0, dir = 2;
  double offX = 0, offY = 0; // 移動中のずれ（ピクセル）
  int walkFrame = 0, walkCount = 0;
  int? holdDir;
  bool noclip = false;
  bool dash = false;
  late final Ticker ticker;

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
    SystemChrome.setPreferredOrientations([]);
    super.dispose();
  }

  Future<void> _load() async {
    try {
      await game.load((s) => setState(() => log = s));
      final pg = await game.image(game.playerGraphic);
      if (pg != null) player = CharSheet(pg);
      final sp = game.startPos;
      final list = game.mapList;
      if (sp != null && list.any((m) => m.$1 == sp.$1)) {
        await _openMap(list.firstWhere((m) => m.$1 == sp.$1), sp.$2, sp.$3);
      } else if (list.isNotEmpty) {
        await _openMap(list.first, null, null);
      }
      setState(() => ready = true);
    } catch (e, st) {
      setState(() => error = '$e\n$st');
    }
  }

  Future<void> _openMap((int, String, String) m, int? x, int? y) async {
    setState(() => log = 'マップを読んでいます: ${m.$2}');
    final mp = await game.loadMap(m.$3);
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
    final sprites = <(MapEvent, CharSheet?)>[];
    for (final e in mp.events) {
      if (e.pages.isEmpty) continue;
      final g = e.pages.first.graphic;
      final im = g.isEmpty ? null : await game.image(g);
      sprites.add((e, im == null ? null : CharSheet(im)));
    }
    chunks.clear();
    setState(() {
      map = mp;
      ts = t;
      baseImg = b;
      autoImgs = autos;
      chip = b != null ? b.width ~/ 8 : 32;
      evSprites = sprites;
      mapName = m.$2.isEmpty ? m.$3 : m.$2;
      px = (x ?? mp.width ~/ 2).clamp(0, mp.width - 1);
      py = (y ?? mp.height ~/ 2).clamp(0, mp.height - 1);
      offX = offY = 0;
    });
    _placeOnFloor(keep: x != null);
  }

  /// 立っている所から上下左右どこにも行けないなら、いちばん近い歩ける場所へ移す
  bool _canStand(int x, int y) => !_blocked(x, y);
  bool _canMoveFrom(int x, int y) =>
      _canStand(x + 1, y) || _canStand(x - 1, y) || _canStand(x, y + 1) || _canStand(x, y - 1);

  void _placeOnFloor({bool keep = false}) {
    final m = map;
    if (m == null || noclip) return;
    if (_canStand(px, py) && _canMoveFrom(px, py)) return;
    final seen = <int>{py * m.width + px};
    final q = <(int, int)>[(px, py)];
    for (var i = 0; i < q.length && i < 50000; i++) {
      final (x, y) = q[i];
      if (_canStand(x, y) && _canMoveFrom(x, y)) {
        setState(() {
          px = x;
          py = y;
        });
        if (keep) _toast('初期位置が壁の中だったので、近くの床に移しました（イベントはまだ動きません）');
        return;
      }
      for (final (dx, dy) in const [(1, 0), (-1, 0), (0, 1), (0, -1)]) {
        final nx = x + dx, ny = y + dy;
        if (nx < 0 || ny < 0 || nx >= m.width || ny >= m.height) continue;
        if (seen.add(ny * m.width + nx)) q.add((nx, ny));
      }
    }
    _toast('このマップには歩ける場所がありません。「すり抜け」を使うか、別のマップを選んでください');
  }

  void _toast(String s) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s), duration: const Duration(seconds: 2)));
  }

  // --- 通行判定（簡易）
  bool _blocked(int x, int y) {
    final m = map;
    if (m == null) return true;
    if (x < 0 || y < 0 || x >= m.width || y >= m.height) return true;
    if (noclip) return false;
    final t = ts;
    if (t != null && m.tiles != null) {
      for (var l = m.layers - 1; l >= 0; l--) {
        final v = m.tile(l, x, y);
        if (v == 0 || v == 100000) continue;
        final f = t.flagOf(v);
        if ((f & 0x0F) == 0x0F) return true;
        if ((f & 0x10) != 0) break; // 下のレイヤーを見ない設定（推定）
      }
    }
    for (final s in evSprites) {
      if (s.$2 != null && s.$1.x == x && s.$1.y == y) return true;
    }
    return false;
  }

  void _tick(Duration _) {
    if (!ready || map == null) return;
    final speed = (dash ? 8.0 : 4.0) * chip / 32;
    var changed = false;
    if (offX != 0 || offY != 0) {
      offX = (offX > 0 ? math.max(0.0, offX - speed) : math.min(0.0, offX + speed)).toDouble();
      offY = (offY > 0 ? math.max(0.0, offY - speed) : math.min(0.0, offY + speed)).toDouble();
      if (++walkCount % 8 == 0) walkFrame = (walkFrame + 1) % 4;
      changed = true;
    } else if (holdDir != null) {
      final d = holdDir!;
      dir = d;
      final nx = px + (d == 4 ? -1 : d == 6 ? 1 : 0);
      final ny = py + (d == 8 ? -1 : d == 2 ? 1 : 0);
      if (!_blocked(nx, ny)) {
        px = nx;
        py = ny;
        offX = (d == 4 ? 1 : d == 6 ? -1 : 0) * chip.toDouble();
        offY = (d == 8 ? 1 : d == 2 ? -1 : 0) * chip.toDouble();
      }
      changed = true;
    } else if (walkFrame != 0) {
      walkFrame = 0;
      changed = true;
    }
    if (changed) setState(() {});
  }

  // --- 描画用: 16x16 タイルのかたまりを画像にしてためておく
  static const chunkTiles = 16;
  ui.Image? chunk(int cx, int cy) {
    final key = cx * 100000 + cy;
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
          final dx = tx * cs, dy = ty * cs;
          if (v >= 100000) {
            if (v == 100000) continue;
            final ai = v ~/ 100000 - 1;
            final a = ai < autoImgs.length ? autoImgs[ai] : null;
            if (a == null) continue;
            final q = v % 100000;
            final ds = [q ~/ 1000 % 10, q ~/ 100 % 10, q ~/ 10 % 10, q % 10];
            const qx = [0, 1, 0, 1], qy = [0, 0, 1, 1];
            for (var k = 0; k < 4; k++) {
              final s = Rect.fromLTWH(qx[k] * hs, ds[k] * cs + qy[k] * hs, hs, hs);
              cv.drawImageRect(a, s, Rect.fromLTWH(dx + qx[k] * hs, dy + qy[k] * hs, hs, hs), p);
            }
          } else if (v > 0 && b != null) {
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
    if (sel != null) await _openMap(sel, null, null);
  }

  void _info() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(game.info.title.isEmpty ? widget.entry.name : game.info.title),
        content: SingleChildScrollView(
          child: Text([
            if (game.info.version.isNotEmpty) game.info.version,
            'アーカイブ: ${game.fs.archives.length}個（暗号 ${game.fs.archives.map((a) => '0x${a.cryptVersion.toRadixString(16)}').toSet().join(',')}）',
            'マップ: ${game.mapList.length}',
            'タイルセット: ${game.tilesets.length}',
            'コモンイベント: ${game.commons.length}',
            'DB: ${game.db?.types.length ?? 0} / 可変DB: ${game.cdb?.types.length ?? 0} / システムDB: ${game.sysDb?.types.length ?? 0}',
            '現在: $mapName ($px,$py)',
            '',
            '※ いまはマップの表示と歩行だけです。イベント（会話・戦闘など）はまだ動きません。',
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
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(children: [
        Positioned.fill(child: CustomPaint(painter: _MapPainter(this))),
        Positioned(
          top: 8,
          left: 8,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            color: Colors.black54,
            child: Text('$mapName  ($px,$py)', style: const TextStyle(fontSize: 12)),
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
        Positioned(left: 24, bottom: 24, child: _DPad(onDir: (d) => holdDir = d)),
        Positioned(
          right: 32,
          bottom: 40,
          child: GestureDetector(
            onTapDown: (_) => setState(() => dash = true),
            onTapUp: (_) => setState(() => dash = false),
            onTapCancel: () => setState(() => dash = false),
            child: CircleAvatar(radius: 34, backgroundColor: dash ? Colors.white38 : Colors.white24, child: const Text('ダッシュ')),
          ),
        ),
      ]),
    );
  }

  Widget _btn(IconData i, String t, VoidCallback f) => Padding(
        padding: const EdgeInsets.only(left: 4),
        child: Material(
          color: Colors.black54,
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            onTap: f,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Row(children: [Icon(i, size: 18), const SizedBox(width: 4), Text(t, style: const TextStyle(fontSize: 12))]),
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
    final m = s.map;
    if (m == null) return;
    final cs = s.chip.toDouble();
    // ウディタの標準画面 640x480 を画面いっぱいに（比率は保つ）
    const vw = 640.0, vh = 480.0;
    final scale = math.min(size.width / vw, size.height / vh);
    final ox = (size.width - vw * scale) / 2, oy = (size.height - vh * scale) / 2;
    canvas.save();
    canvas.translate(ox, oy);
    canvas.scale(scale);
    canvas.clipRect(const Rect.fromLTWH(0, 0, vw, vh));
    // カメラ（プレイヤー中心、端で止める）
    final pxp = s.px * cs + s.offX + cs / 2, pyp = s.py * cs + s.offY + cs / 2;
    final mw = m.width * cs, mh = m.height * cs;
    var camX = pxp - vw / 2, camY = pyp - vh / 2;
    camX = mw <= vw ? (mw - vw) / 2 : camX.clamp(0.0, mw - vw).toDouble();
    camY = mh <= vh ? (mh - vh) / 2 : camY.clamp(0.0, mh - vh).toDouble();
    canvas.translate(-camX, -camY);
    final p = Paint()..filterQuality = FilterQuality.none;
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
    for (final e in s.evSprites) {
      final sh = e.$2;
      if (sh == null) continue;
      final pg = e.$1.pages.first;
      final d = pg.dir;
      items.add((e.$1.y.toDouble(), () {
        final src = sh.src(d, 1);
        final dst = Rect.fromLTWH(e.$1.x * cs + cs / 2 - sh.cw / 2, e.$1.y * cs + cs - sh.ch, sh.cw, sh.ch);
        canvas.drawImageRect(sh.img, src, dst, p);
      }));
    }
    final pl = s.player;
    if (pl != null) {
      final f = const [1, 0, 1, 2][s.walkFrame];
      items.add((s.py + s.offY / cs, () {
        final src = pl.src(s.dir, f);
        final dst = Rect.fromLTWH(pxp - pl.cw / 2, pyp + cs / 2 - pl.ch, pl.cw, pl.ch);
        canvas.drawImageRect(pl.img, src, dst, p);
      }));
    } else {
      items.add((s.py.toDouble(), () => canvas.drawCircle(Offset(pxp, pyp), cs / 3, Paint()..color = Colors.redAccent)));
    }
    items.sort((a, b) => a.$1.compareTo(b.$1));
    for (final it in items) {
      it.$2();
    }
    canvas.restore();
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
