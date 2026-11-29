// 屋上の百合霊さん プレーヤー（ライアーソフト codeX RScript のゲームファイルを直接再生）
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'engine.dart';
import 'gsc.dart';
import 'wcg.dart';

const defaultDir = '/storage/emulated/0/Download/屋上の百合霊さんフルコーラス';
const stageW = 800.0;
const stageH = 600.0;
const slotX = [100.0, 220.0, 400.0, 580.0, 700.0];

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const App());
}

class App extends StatelessWidget {
  const App({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '百合霊さん',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xFF6A8FD8), brightness: Brightness.dark),
        useMaterial3: true,
      ),
      home: const HomePage(),
    );
  }
}

/// フォルダ指定のゆれ（親フォルダ / Files フォルダ）を吸収する
String? resolveGameDir(String path) {
  path = path.trim();
  if (path.endsWith('/')) path = path.substring(0, path.length - 1);
  for (final p in [path, '$path/Files']) {
    if (File('$p/scr.xfl').existsSync()) return p;
  }
  return null;
}

Future<bool> ensureStoragePermission() async {
  if (await Permission.manageExternalStorage.isGranted) return true;
  final r = await Permission.manageExternalStorage.request();
  if (r.isGranted) return true;
  final s = await Permission.storage.request();
  return s.isGranted;
}

// ---------------- ホーム ----------------
class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  String _dir = defaultDir;
  String _status = '';
  Game? _game;
  Map<String, dynamic>? _save;
  List<int> _scenes = [];

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final sp = await SharedPreferences.getInstance();
    _dir = sp.getString('dir') ?? defaultDir;
    final s = sp.getString('save');
    if (s != null) {
      try {
        _save = jsonDecode(s) as Map<String, dynamic>;
      } catch (_) {}
    }
    await _openGame();
  }

  Future<void> _openGame() async {
    setState(() => _status = '読み込み中…');
    if (!await ensureStoragePermission()) {
      setState(() => _status = 'ファイルへのアクセスが許可されていません。\n設定で「すべてのファイルへのアクセス」を許可してください。');
      return;
    }
    final d = resolveGameDir(_dir);
    if (d == null) {
      setState(() => _status = 'scr.xfl が見つかりません。\nゲームのフォルダを指定してください。');
      return;
    }
    try {
      final g = Game.open(d);
      final scenes = g.sceneNumbers();
      setState(() {
        _game = g;
        _scenes = scenes;
        _status = '';
      });
    } catch (e) {
      setState(() => _status = '読み込みに失敗しました: $e');
    }
  }

  Future<void> _editDir() async {
    final c = TextEditingController(text: _dir);
    final r = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('ゲームのフォルダ'),
        content: TextField(controller: c, maxLines: 3),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('キャンセル')),
          TextButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('OK')),
        ],
      ),
    );
    if (r == null) return;
    _dir = r.trim();
    (await SharedPreferences.getInstance()).setString('dir', _dir);
    await _openGame();
  }

  Future<void> _openCalendar({int? start, Map<String, dynamic>? save}) async {
    final g = _game;
    if (g == null) return;
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => CalendarPage(game: g, scenes: _scenes, start: start, save: save)),
    );
    final s = (await SharedPreferences.getInstance()).getString('save');
    setState(() => _save = s == null ? null : jsonDecode(s) as Map<String, dynamic>);
  }

  Future<void> _newGame({bool june = false}) async {
    final g = _game;
    if (g == null) return;
    final old = await loadGlobals();
    if (old.isNotEmpty && mounted) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          content: const Text('いまの進み具合（既読・選んだ選択肢）を消して始めます。よろしいですか？'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('やめる')),
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('始める')),
          ],
        ),
      );
      if (ok != true) return;
    }
    final v = <int, int>{};
    if (june) applyJuneStart(g, v);
    await saveGlobals(v);
    final sp = await SharedPreferences.getInstance();
    await sp.remove('save');
    await _openCalendar(start: june ? null : 1001);
  }

  Future<void> _play({int? scene, Map<String, dynamic>? save}) async {
    final g = _game;
    if (g == null) return;
    if (save != null && save['cal'] == true) {
      await _openCalendar(save: save);
      return;
    }
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => PlayerPage(game: g, scene: scene, save: save, scenes: _scenes)),
    );
    final s = (await SharedPreferences.getInstance()).getString('save');
    setState(() => _save = s == null ? null : jsonDecode(s) as Map<String, dynamic>);
  }

  @override
  Widget build(BuildContext context) {
    final g = _game;
    return Scaffold(
      appBar: AppBar(
        title: const Text('屋上の百合霊さん'),
        actions: [
          IconButton(icon: const Icon(Icons.folder_open), tooltip: 'フォルダ', onPressed: _editDir),
        ],
      ),
      body: g == null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(_status, textAlign: TextAlign.center),
                  const SizedBox(height: 16),
                  Text(_dir, style: const TextStyle(fontSize: 12, color: Colors.white54)),
                  const SizedBox(height: 16),
                  FilledButton(onPressed: _editDir, child: const Text('フォルダを指定')),
                  TextButton(onPressed: _openGame, child: const Text('もう一度読む')),
                ]),
              ),
            )
          : ListView(
              children: [
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Wrap(spacing: 12, runSpacing: 8, children: [
                    if (_save != null)
                      FilledButton.icon(
                        icon: const Icon(Icons.play_arrow),
                        label: Text('続きから（${_save!['scene']}）'),
                        onPressed: () => _play(save: _save),
                      ),
                    FilledButton.tonalIcon(
                      icon: const Icon(Icons.calendar_month),
                      label: const Text('カレンダー'),
                      onPressed: () => _openCalendar(),
                    ),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.restart_alt),
                      label: const Text('最初から'),
                      onPressed: () => _newGame(),
                    ),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.fast_forward),
                      label: const Text('６月から'),
                      onPressed: () => _newGame(june: true),
                    ),
                  ]),
                ),
                const Divider(),
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 4, 16, 4),
                  child: Text('シーン選択（進み具合には残りません）', style: TextStyle(color: Colors.white70)),
                ),
                for (final n in _scenes) _SceneTile(game: g, no: n, onTap: () => _play(scene: n)),
              ],
            ),
    );
  }
}

class _SceneTile extends StatelessWidget {
  final Game game;
  final int no;
  final VoidCallback onTap;
  const _SceneTile({required this.game, required this.no, required this.onTap});

  @override
  Widget build(BuildContext context) {
    String sub = '';
    try {
      final g = game.script(no);
      if (g != null) {
        final m = g.code.firstWhere((i) => i.op == 0x51, orElse: () => const Instr(0, 0, []));
        if (m.op == 0x51) sub = cleanText(g.str(m.a[5]));
      }
    } catch (_) {}
    return ListTile(
      dense: true,
      leading: Text('$no', style: const TextStyle(fontFeatures: [ui.FontFeature.tabularFigures()])),
      title: Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis),
      onTap: onTap,
    );
  }
}

// ---------------- 画像の読み込み（解読は別スレッド） ----------------
class ImageStore {
  final Game game;
  final Map<String, ui.Image> _cache = {};
  final List<String> _order = [];
  final Map<String, Future<ui.Image?>> _loading = {};

  final int keep;
  ImageStore(this.game, {this.keep = 24});

  ui.Image? peek(String arc, String name) => _cache['$arc/$name'];

  Future<ui.Image?> get(String arc, String name) {
    final key = '$arc/$name';
    final c = _cache[key];
    if (c != null) return Future.value(c);
    return _loading[key] ??= _load(arc, name, key);
  }

  Future<ui.Image?> _load(String arc, String name, String key) async {
    try {
      final x = game.arc(arc);
      final bytes = x?.read(name);
      if (bytes == null) return null;
      final img = await compute(decodeWcg, bytes);
      final c = Completer<ui.Image>();
      ui.decodeImageFromPixels(img.rgba, img.width, img.height, ui.PixelFormat.rgba8888, c.complete);
      final im = await c.future;
      _cache[key] = im;
      _order.add(key);
      while (_order.length > keep) {
        _cache.remove(_order.removeAt(0));
      }
      return im;
    } catch (_) {
      return null;
    } finally {
      _loading.remove(key);
    }
  }
}

// ---------------- 音 ----------------
class Sound {
  final Game game;
  final AudioPlayer voice = AudioPlayer();
  final AudioPlayer bgm = AudioPlayer();
  final AudioPlayer se = AudioPlayer();
  String? _tmp;
  int _bgmTrack = -1;
  int _flip = 0;

  Sound(this.game);

  /// 一時ファイルに書いて場所を返す。中身が Ogg Vorbis 入りの wav（形式 0x6771 など）のときは、
  /// Android では鳴らないので中の Ogg だけを取り出して .ogg として書く。
  Future<String> _file(String name, List<int> bytes) async {
    _tmp ??= (await getTemporaryDirectory()).path;
    var data = bytes;
    var fname = name;
    final ogg = _oggStart(bytes);
    if (ogg >= 0) {
      data = bytes.sublist(ogg);
      fname = name.replaceAll(RegExp(r'\.wav$'), '.ogg');
    }
    final f = File('$_tmp/$fname');
    await f.writeAsBytes(data, flush: true);
    return f.path;
  }

  static int _oggStart(List<int> b) {
    if (b.length < 16 || b[0] != 0x52 || b[1] != 0x49 || b[2] != 0x46 || b[3] != 0x46) return -1;
    final end = b.length < 4096 ? b.length - 4 : 4092;
    for (var i = 12; i < end; i++) {
      if (b[i] == 0x4F && b[i + 1] == 0x67 && b[i + 2] == 0x67 && b[i + 3] == 0x53) return i;
    }
    return -1;
  }

  Future<void> playVoice(int id) async {
    await voice.stop();
    if (id <= 0) return;
    try {
      final top = game.arc('voice');
      if (top == null) return;
      final folder = id ~/ 10000;
      final x = folder == 0 ? top : top.sub('$folder.xfl');
      final b = x?.read('${num4(id % 10000)}.wav');
      if (b == null) return;
      _flip ^= 1;
      await voice.setFilePath(await _file('voice$_flip.wav', b));
      voice.play();
    } catch (_) {}
  }

  Future<void> stopVoice() => voice.stop();

  Future<void> playBgm(int track) async {
    if (track == _bgmTrack) return;
    _bgmTrack = track;
    try {
      await bgm.stop();
      if (track <= 0) return;
      final b = game.arc('bgm')?.read('track${track.toString().padLeft(2, '0')}.wav');
      if (b == null) return;
      await bgm.setFilePath(await _file('bgm.wav', b));
      await bgm.setLoopMode(LoopMode.one);
      bgm.setVolume(0.6);
      bgm.play();
    } catch (_) {}
  }

  Future<void> playSe(int id) async {
    try {
      final b = game.arc('wav')?.read('${num4(id)}.wav');
      if (b == null) return;
      _flip ^= 2;
      await se.setFilePath(await _file('se${_flip >> 1}.wav', b));
      se.play();
    } catch (_) {}
  }

  void pauseAll() {
    voice.pause();
    bgm.pause();
  }

  void resumeBgm() {
    if (_bgmTrack > 0) bgm.play();
  }

  void dispose() {
    voice.dispose();
    bgm.dispose();
    se.dispose();
  }
}

// ---------------- 再生画面 ----------------
class PlayerPage extends StatefulWidget {
  final Game game;
  final int? scene;
  final Map<String, dynamic>? save;
  final List<int> scenes;
  /// カレンダーから遊ぶとき true。変数（既読・フラグ）を引き継いで保存し、シーンが終わったらカレンダーへ戻る
  final bool calendar;
  final Map<int, int>? globals;
  const PlayerPage(
      {super.key, required this.game, this.scene, this.save, required this.scenes, this.calendar = false, this.globals});

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> with WidgetsBindingObserver {
  late final Engine eng = Engine(widget.game);
  late final ImageStore images = ImageStore(widget.game);
  late final Sound sound = Sound(widget.game);

  String _name = '';
  String _text = '';
  ChoiceReq? _choice;
  bool _ended = false;
  bool _hideWindow = false;
  int _lastPos = 0;
  final List<(String, String)> _log = [];

  ui.Image? _bgImg;
  final List<ui.Image?> _spImg = List.filled(5, null);
  int _shownBg = -1;
  final List<int> _shownSp = List.filled(5, -1);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    if (widget.save == null && widget.globals != null) eng.vars.addAll(widget.globals!);
    final ok = widget.save != null
        ? eng.restore(widget.save!)
        : eng.load(widget.scene ?? widget.scenes.first);
    if (!ok) {
      _ended = true;
      _text = 'シーンを読み込めませんでした';
    } else {
      _advance();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    sound.dispose();
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      sound.pauseAll();
    } else if (state == AppLifecycleState.resumed) {
      sound.resumeBgm();
    }
  }

  Future<void> _saveNow() async {
    final sp = await SharedPreferences.getInstance();
    sp.setString('save', jsonEncode({...eng.snapshot(_lastPos), 'cal': widget.calendar}));
  }

  Future<void> _saveGlobals() async {
    if (!widget.calendar) return;
    await saveGlobals(eng.vars);
  }

  void _syncVisuals() {
    if (eng.bg != _shownBg) {
      final id = eng.bg;
      _shownBg = id;
      images.get('grpe', '${num4(id)}.wcg').then((im) {
        if (!mounted || _shownBg != id) return;
        setState(() => _bgImg = im);
      });
    }
    for (var i = 0; i < 5; i++) {
      final id = eng.sprites[i];
      if (id == _shownSp[i]) continue;
      _shownSp[i] = id;
      final f = spriteFile(id);
      if (f == null) {
        _spImg[i] = null;
        continue;
      }
      images.get(f.$1, f.$2).then((im) {
        if (!mounted || _shownSp[i] != id) return;
        setState(() => _spImg[i] = im);
      });
    }
    sound.playBgm(eng.bgm);
    if (eng.seRequest > 0) {
      sound.playSe(eng.seRequest);
      eng.seRequest = 0;
    }
  }

  void _advance() {
    if (_ended || _choice != null) return;
    for (var hop = 0; hop < 12; hop++) {
      final r = eng.step();
      _syncVisuals();
      if (r is Line) {
        setState(() {
          if (r.append) {
            _text = _text + r.text;
          } else {
            _name = r.name;
            _text = r.text;
            _lastPos = r.pos;
          }
          _log.add((r.name, r.text));
          if (_log.length > 200) _log.removeAt(0);
        });
        sound.playVoice(r.voice);
        _saveNow();
        return;
      }
      if (r is ChoiceReq) {
        sound.stopVoice();
        setState(() => _choice = r);
        return;
      }
      if (r is SceneEnd) {
        _saveGlobals();
        final next = _nextScene(r.next);
        if (next == null || !eng.load(next)) {
          if (widget.calendar) {
            SharedPreferences.getInstance().then((sp) => sp.remove('save'));
          }
          setState(() {
            _ended = true;
            _name = '';
            _text = widget.calendar ? '（タップでカレンダーへ）' : '（おしまい）';
          });
          return;
        }
        continue;
      }
    }
  }

  int? _nextScene(int? fromScript) {
    if (fromScript != null && fromScript > 0 && widget.game.script(fromScript) != null) {
      return fromScript;
    }
    if (widget.calendar) return null;
    final i = widget.scenes.indexOf(eng.scene);
    if (i >= 0 && i + 1 < widget.scenes.length) return widget.scenes[i + 1];
    return null;
  }

  void _pick(int i) {
    final c = _choice;
    if (c == null) return;
    setState(() => _choice = null);
    eng.choose(c, i);
    _advance();
  }

  void _showLog() {
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        child: SizedBox(
          width: 600,
          height: 400,
          child: ListView.builder(
            reverse: true,
            itemCount: _log.length,
            itemBuilder: (_, i) {
              final e = _log[_log.length - 1 - i];
              return ListTile(
                dense: true,
                title: Text(e.$1.isEmpty ? e.$2 : '【${e.$1}】${e.$2}'),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _stage() {
    final children = <Widget>[
      Positioned.fill(child: Container(color: Colors.black)),
      if (_bgImg != null) Positioned.fill(child: RawImage(image: _bgImg, fit: BoxFit.cover)),
    ];
    for (var i = 0; i < 5; i++) {
      final im = _spImg[i];
      if (im == null) continue;
      children.add(Positioned(
        left: slotX[i] - im.width / 2,
        top: stageH / 2 - im.height / 2,
        width: im.width.toDouble(),
        height: im.height.toDouble(),
        child: RawImage(image: im),
      ));
    }
    if (!_hideWindow) {
      children.add(Positioned(
        left: 20,
        right: 20,
        bottom: 12,
        height: 150,
        child: Container(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 10),
          decoration: BoxDecoration(
            color: const Color(0xCC101828),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: const Color(0x667AA0E8)),
          ),
          child: Text(_text,
              style: const TextStyle(fontSize: 22, height: 1.45, color: Colors.white)),
        ),
      ));
      if (_name.isNotEmpty) {
        children.add(Positioned(
          left: 36,
          bottom: 150,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
            decoration: BoxDecoration(
              color: const Color(0xE03A5BA8),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(_name, style: const TextStyle(fontSize: 20, color: Colors.white)),
          ),
        ));
      }
    }
    final c = _choice;
    if (c != null) {
      children.add(Positioned.fill(
        child: Container(
          color: const Color(0x88000000),
          alignment: Alignment.center,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (c.prompt.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Text(c.prompt, style: const TextStyle(fontSize: 22, color: Colors.white70)),
              ),
            for (var i = 0; i < c.options.length; i++)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: SizedBox(
                  width: 560,
                  child: FilledButton(
                    style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
                    onPressed: () => _pick(i),
                    child: Text(c.options[i], style: const TextStyle(fontSize: 20)),
                  ),
                ),
              ),
          ]),
        ),
      ));
    }
    return SizedBox(width: stageW, height: stageH, child: Stack(clipBehavior: Clip.hardEdge, children: children));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              if (_hideWindow) {
                setState(() => _hideWindow = false);
              } else if (_ended && widget.calendar) {
                Navigator.pop(context);
              } else {
                _advance();
              }
            },
            onLongPress: () => setState(() => _hideWindow = !_hideWindow),
            child: Center(
              child: AspectRatio(
                aspectRatio: stageW / stageH,
                child: FittedBox(child: _stage()),
              ),
            ),
          ),
        ),
        Positioned(
          right: 8,
          top: 8,
          child: Column(children: [
            IconButton(
              icon: const Icon(Icons.arrow_back, color: Colors.white54),
              tooltip: '戻る',
              onPressed: () => Navigator.pop(context),
            ),
            IconButton(
              icon: const Icon(Icons.history, color: Colors.white54),
              tooltip: 'ログ',
              onPressed: _showLog,
            ),
            IconButton(
              icon: const Icon(Icons.replay, color: Colors.white54),
              tooltip: 'ボイス再生',
              onPressed: () => sound.voice.seek(Duration.zero).then((_) => sound.voice.play()),
            ),
          ]),
        ),
      ]),
    );
  }
}


// ---------------- 進み具合（既読・フラグ）の保存 ----------------
Future<Map<int, int>> loadGlobals() async {
  final s = (await SharedPreferences.getInstance()).getString('gvars');
  if (s == null) return {};
  try {
    return (jsonDecode(s) as Map).map((k, v) => MapEntry(int.parse(k.toString()), (v as num).toInt()));
  } catch (_) {
    return {};
  }
}

Future<void> saveGlobals(Map<int, int> v) async {
  final m = <String, int>{};
  v.forEach((k, x) {
    if (x != 0 && k != 7971) m['$k'] = x;
  });
  await (await SharedPreferences.getInstance()).setString('gvars', jsonEncode(m));
}

// ---------------- カレンダー ----------------
class CalendarPage extends StatefulWidget {
  final Game game;
  final List<int> scenes;
  final int? start;
  final Map<String, dynamic>? save;
  const CalendarPage({super.key, required this.game, required this.scenes, this.start, this.save});

  @override
  State<CalendarPage> createState() => _CalendarPageState();
}

class _CalendarPageState extends State<CalendarPage> with TickerProviderStateMixin {
  late final ImageStore images = ImageStore(widget.game, keep: 120);
  Map<int, List<CalDay>> _months = {};
  TabController? _tab;
  bool _busy = true;

  static const months = [4, 5, 6, 7, 8, 9, 10, 11];
  static const wd = ['月', '火', '水', '木', '金', '土', '日'];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (widget.save != null) {
        await _playWith(save: widget.save);
      } else if (widget.start != null) {
        await _playWith(scene: widget.start);
      } else {
        await _reload();
      }
    });
  }

  @override
  void dispose() {
    _tab?.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final g = await loadGlobals();
    final m = <int, List<CalDay>>{};
    for (final mo in months) {
      try {
        m[mo] = calendarMonth(widget.game, g, mo);
      } catch (_) {
        m[mo] = const [];
      }
    }
    // 新しいシーンがある最初の月を開く（無ければ選べる日がある最後の月）
    var idx = months.indexWhere((mo) => m[mo]!.any((d) => d.scenes.any((s) => s.isNew)));
    if (idx < 0) idx = months.lastIndexWhere((mo) => m[mo]!.isNotEmpty);
    if (idx < 0) idx = 0;
    final old = _tab;
    _tab = TabController(length: months.length, vsync: this, initialIndex: idx);
    old?.dispose();
    if (!mounted) return;
    setState(() {
      _months = m;
      _busy = false;
    });
  }

  Future<void> _playWith({int? scene, Map<String, dynamic>? save}) async {
    final g = await loadGlobals();
    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PlayerPage(
            game: widget.game, scene: scene, save: save, scenes: widget.scenes, calendar: true, globals: g),
      ),
    );
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final tab = _tab;
    return Scaffold(
      appBar: AppBar(
        title: const Text('カレンダー'),
        bottom: tab == null
            ? null
            : TabBar(
                controller: tab,
                isScrollable: true,
                tabs: [
                  for (final mo in months)
                    Tab(
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Text('$mo月'),
                        if ((_months[mo] ?? const []).any((d) => d.scenes.any((s) => s.isNew)))
                          const Padding(
                            padding: EdgeInsets.only(left: 4),
                            child: Icon(Icons.circle, size: 8, color: Colors.pinkAccent),
                          ),
                      ]),
                    ),
                ],
              ),
      ),
      body: _busy || tab == null
          ? const Center(child: CircularProgressIndicator())
          : TabBarView(
              controller: tab,
              children: [for (final mo in months) _monthView(mo)],
            ),
    );
  }

  Widget _monthView(int mo) {
    final days = _months[mo] ?? const [];
    if (days.isEmpty) {
      return const Center(child: Text('まだ選べる日はありません', style: TextStyle(color: Colors.white54)));
    }
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        for (final d in days) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
            child: Text(_dateLabel(d), style: const TextStyle(color: Colors.white70, fontWeight: FontWeight.bold)),
          ),
          for (final s in d.scenes)
            _CalSceneTile(game: widget.game, images: images, item: s, onTap: () => _playWith(scene: s.scene)),
        ],
      ],
    );
  }

  String _dateLabel(CalDay d) {
    var w = '';
    try {
      w = wd[DateTime(2012, d.month, d.day).weekday - 1];
    } catch (_) {}
    return '${d.month}月${d.day}日（$w）';
  }
}

class _CalSceneTile extends StatelessWidget {
  final Game game;
  final ImageStore images;
  final CalScene item;
  final VoidCallback onTap;
  const _CalSceneTile({required this.game, required this.images, required this.item, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
        child: Row(children: [
          SizedBox(
            width: 215 * 0.9,
            height: 80 * 0.9,
            child: FutureBuilder<ui.Image?>(
              future: images.get('grpo_sys3', '${num4(item.scene)}.wcg'),
              builder: (_, snap) {
                final im = snap.data;
                if (im == null) {
                  return Container(
                    alignment: Alignment.centerLeft,
                    padding: const EdgeInsets.only(left: 8),
                    child: Text('シーン ${item.scene}'),
                  );
                }
                return ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: ColoredBox(color: const Color(0xFFF8F2F6), child: CustomPaint(painter: _TitlePainter(im))),
                );
              },
            ),
          ),
          const SizedBox(width: 8),
          if (item.isNew)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(color: Colors.pinkAccent, borderRadius: BorderRadius.circular(4)),
              child: const Text('NEW', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
            )
          else
            const Text('既読', style: TextStyle(fontSize: 11, color: Colors.white38)),
          const Spacer(),
          Text('${item.scene}', style: const TextStyle(fontSize: 11, color: Colors.white24)),
        ]),
      ),
    );
  }
}

/// シーン題名の画像（280×80）の左側だけ描く（右端の「New」おばけは自前の印で出す）
class _TitlePainter extends CustomPainter {
  final ui.Image im;
  _TitlePainter(this.im);

  @override
  void paint(Canvas canvas, Size size) {
    final sw = im.width < 215 ? im.width.toDouble() : 215.0;
    canvas.drawImageRect(
      im,
      Rect.fromLTWH(0, 0, sw, im.height.toDouble()),
      Offset.zero & size,
      Paint()..filterQuality = FilterQuality.medium,
    );
  }

  @override
  bool shouldRepaint(covariant _TitlePainter old) => old.im != im;
}
