// 屋上の百合霊さん プレーヤー（ライアーソフト codeX RScript のゲームファイルを直接再生）
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:just_audio/just_audio.dart';
import 'package:media_kit/media_kit.dart';
import 'lwg.dart';
import 'msk.dart';
import 'package:media_kit_video/media_kit_video.dart';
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

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  await Prefs.load();
  // 横向き固定（画面の行き来で縦にならないように）
  SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
  runApp(const App());
}

/// 環境設定（音量・オートの速さ）
class Prefs {
  static double bgm = 0.6, se = 1.0, voice = 1.0;
  static double autoWait = 1.2; // オートで次へ進むまでの間（秒、ボイスが無いときは文字数ぶん足す）
  // 原作の環境設定（grps.xfl confscrn.lwg）
  static bool bgmOn = true, seOn = true, voiceOn = true;
  static bool effects = true; // 画像効果
  static bool voiceStop = true; // ボイス停止（次へ進むとボイスを止める）
  static int msgSpeed = 1; // メッセージスピード 0 ゆっくり / 1 普通 / 2 ノーウェイト
  static bool skipUnread = false; // メッセージスキップ: 未読文章もとばす
  static bool silent = true; // サイレントモード（裏に回ったら音を止める）
  static bool full = true; // スクリーンモード
  static bool calSave = true; // スケジュール帳セーブ
  static double get bgmV => bgmOn ? bgm : 0;
  static double get seV => seOn ? se : 0;
  static double get voiceV => voiceOn ? voice : 0;
  static int get charMs => const [60, 25, 0][msgSpeed.clamp(0, 2)];
  static void applyScreen() =>
      SystemChrome.setEnabledSystemUIMode(full ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
  static Future<void> load() async {
    final sp = await SharedPreferences.getInstance();
    bgmOn = sp.getBool('on_bgm') ?? bgmOn;
    seOn = sp.getBool('on_se') ?? seOn;
    voiceOn = sp.getBool('on_voice') ?? voiceOn;
    effects = sp.getBool('effects') ?? effects;
    voiceStop = sp.getBool('voice_stop') ?? voiceStop;
    msgSpeed = sp.getInt('msg_speed') ?? msgSpeed;
    skipUnread = sp.getBool('skip_unread') ?? skipUnread;
    silent = sp.getBool('silent') ?? silent;
    full = sp.getBool('full') ?? full;
    calSave = sp.getBool('cal_save') ?? calSave;
    bgm = sp.getDouble('vol_bgm') ?? bgm;
    se = sp.getDouble('vol_se') ?? se;
    voice = sp.getDouble('vol_voice') ?? voice;
    autoWait = sp.getDouble('auto_wait') ?? autoWait;
  }

  static Future<void> save() async {
    final sp = await SharedPreferences.getInstance();
    await sp.setDouble('vol_bgm', bgm);
    await sp.setDouble('vol_se', se);
    await sp.setDouble('vol_voice', voice);
    await sp.setDouble('auto_wait', autoWait);
    await sp.setBool('on_bgm', bgmOn);
    await sp.setBool('on_se', seOn);
    await sp.setBool('on_voice', voiceOn);
    await sp.setBool('effects', effects);
    await sp.setBool('voice_stop', voiceStop);
    await sp.setInt('msg_speed', msgSpeed);
    await sp.setBool('skip_unread', skipUnread);
    await sp.setBool('silent', silent);
    await sp.setBool('full', full);
    await sp.setBool('cal_save', calSave);
  }
}

class App extends StatelessWidget {
  const App({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '百合霊さん',
      debugShowCheckedModeBanner: false,
      // 日本語として表示する（指定しないと漢字が中国語の字形になる）
      locale: const Locale('ja', 'JP'),
      supportedLocales: const [Locale('ja', 'JP')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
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
  bool _menu = false; // 環境設定（フォルダ・シーン選択など）を開いているか
  bool _moviePlayed = false;
  bool _canLoad = false;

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
      // オープニングムービー（起動して最初の1回）
      final mov = File('$d/mov/0002.mpg');
      if (!_moviePlayed && mov.existsSync() && mounted) {
        _moviePlayed = true;
        await Navigator.push(context, MaterialPageRoute(builder: (_) => MoviePage(path: mov.path)));
      }
      setState(() {
        _game = g;
        _scenes = scenes;
        _status = '';
      });
      await _refreshLoad();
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

  Future<void> _openCalendar({int? start, Map<String, dynamic>? save, int? month}) async {
    final g = _game;
    if (g == null) return;
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => CalendarPage(game: g, scenes: _scenes, start: start, save: save, month: month)),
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
    final r = await Navigator.push<Map<String, dynamic>>(
      context,
      MaterialPageRoute(builder: (_) => PlayerPage(game: g, scene: scene, save: save, scenes: _scenes)),
    );
    final s = (await SharedPreferences.getInstance()).getString('save');
    setState(() => _save = s == null ? null : jsonDecode(s) as Map<String, dynamic>);
    if (r != null) await _loadSlot(r);
  }

  /// セーブ枠（または自動保存）から再開
  Future<void> _loadSlot(Map<String, dynamic> r) async {
    if (r['view'] == true) {
      await saveGlobals(slotVars(r));
      await _openCalendar(month: (r['month'] as num?)?.toInt());
      return;
    }
    if (r['cal'] == true) await saveGlobals(slotVars(r));
    await _play(save: r);
  }

  Future<void> _titleLoad() async {
    final g = _game;
    if (g == null) return;
    final r = await Navigator.push<Map<String, dynamic>>(
        context, MaterialPageRoute(builder: (_) => SaveLoadPage(game: g, resume: _save)));
    if (r != null) await _loadSlot(r);
  }

  @override
  Future<void> _refreshLoad() async {
    final any = await hasAnySlot();
    if (mounted) setState(() => _canLoad = any || _save != null);
  }

  Future<void> _titleStart() async {
    final g = await loadGlobals();
    if (g.isEmpty) {
      await _newGame();
    } else {
      await _openCalendar();
    }
  }

  Widget build(BuildContext context) {
    final g = _game;
    if (g != null && !_menu) {
      return TitleScreen(
        game: g,
        canLoad: _canLoad,
        onStart: () async {
          await _titleStart();
          await _refreshLoad();
        },
        onLoad: () async {
          await _titleLoad();
          await _refreshLoad();
        },
        onSettings: () async => setState(() => _menu = true),
      );
    }
    return PopScope(
      canPop: g == null,
      onPopInvokedWithResult: (did, _) {
        if (!did) setState(() => _menu = false);
      },
      child: Scaffold(
      appBar: AppBar(
        leading: g == null ? null : IconButton(icon: const Icon(Icons.arrow_back), onPressed: () => setState(() => _menu = false)),
        title: Text(g == null ? '屋上の百合霊さん' : '環境設定'),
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
                      icon: const Icon(Icons.music_note),
                      label: const Text('BGM鑑賞'),
                      onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => MusicRoomPage(game: g))),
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
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                  child: FilledButton.tonalIcon(
                    icon: const Icon(Icons.settings),
                    label: const Text('環境設定'),
                    onPressed: () async {
                      await Navigator.push(context,
                          MaterialPageRoute(builder: (_) => ConfigPage(game: g, inGame: false)));
                      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: Wrap(spacing: 12, children: [
                    for (final m in ['0002', '0003'])
                      if (File('${g.dir}/mov/$m.mpg').existsSync())
                        OutlinedButton.icon(
                          icon: const Icon(Icons.movie),
                          label: Text(m == '0002' ? 'ムービー1（オープニング）' : 'ムービー2'),
                          onPressed: () => Navigator.push(
                              context, MaterialPageRoute(builder: (_) => MoviePage(path: '${g.dir}/mov/$m.mpg'))),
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
    ));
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
      Uint8List? bytes;
      final h = name.indexOf('#');
      if (h > 0) {
        // 'savescrn.lwg#bg_save' のように lwg の中の層
        final all = x?.read(name.substring(0, h));
        bytes = all == null ? null : lwgLayerBytes(all, name.substring(h + 1));
      } else {
        bytes = x?.read(name);
      }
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

  Sound(this.game) {
    live.add(this);
  }

  static final Set<Sound> live = {};
  static void applyAll() {
    for (final s in live) {
      s.bgm.setVolume(Prefs.bgmV);
      s.se.setVolume(Prefs.seV);
      s.voice.setVolume(Prefs.voiceV);
    }
  }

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
    if (id <= 0) return; // ボイスの無い行では止めない（止めるかは「ボイス停止」の設定）
    await voice.stop();
    try {
      final top = game.arc('voice');
      if (top == null) return;
      final folder = id ~/ 10000;
      final x = folder == 0 ? top : top.sub('$folder.xfl');
      final b = x?.read('${num4(id % 10000)}.wav');
      if (b == null) return;
      _flip ^= 1;
      await voice.setFilePath(await _file('voice$_flip.wav', b));
      voice.setVolume(Prefs.voiceV);
      voice.play();
    } catch (_) {}
  }

  Future<void> stopVoice() => voice.stop();

  /// 止めたあと同じ曲をもう一度鳴らせるようにする
  void resetBgm() => _bgmTrack = -1;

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
      bgm.setVolume(Prefs.bgmV);
      bgm.play();
    } catch (_) {}
  }

  Future<void> playSe(int id) async {
    try {
      final b = game.arc('wav')?.read('${num4(id)}.wav');
      if (b == null) return;
      _flip ^= 2;
      await se.setFilePath(await _file('se${_flip >> 1}.wav', b));
      se.setVolume(Prefs.seV);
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
    live.remove(this);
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

class _PlayerPageState extends State<PlayerPage> with WidgetsBindingObserver, SingleTickerProviderStateMixin {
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
  int _shownOv = 0;
  ui.Image? _ovImg;
  Duration _ovDur = Duration.zero;
  int _shownBg = -1;
  final List<int> _shownSp = List.filled(5, -1);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    Prefs.applyScreen();
    if (widget.save == null && widget.globals != null) eng.vars.addAll(widget.globals!);
    _loadRead();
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
    _typeT?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _wipe.dispose();
    if (_readDirty > 0) _saveRead();
    sound.dispose();
    if (!widget.calendar) SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!Prefs.silent) return;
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

  Future<void> _openSave() async {
    if (_ended || _choice != null && _lastPos == 0) return;
    final data = {
      ...eng.snapshot(_lastPos),
      'cal': widget.calendar,
      'text': _name.isEmpty ? _text : '【$_name】$_text',
    };
    await Navigator.push(context, MaterialPageRoute(builder: (_) => SaveLoadPage(game: widget.game, data: data)));
    Prefs.applyScreen();
  }

  Future<void> _openLoad() async {
    final r = await Navigator.push<Map<String, dynamic>>(
        context, MaterialPageRoute(builder: (_) => SaveLoadPage(game: widget.game)));
    if (r != null && mounted) {
      Navigator.pop(context, r);
    } else {
      Prefs.applyScreen();
    }
  }

  Future<void> _saveGlobals() async {
    if (!widget.calendar) return;
    await saveGlobals(eng.vars);
  }

  /// 1コマの長さ（原作のコマ数をミリ秒にする）
  static const frameMs = 22;

  Duration _bgDur = const Duration(milliseconds: 600);
  Duration _spDur = Duration.zero;
  double _veil = 0; // 黒（白）幕の濃さ
  Color _veilColor = Colors.black;
  Duration _veilDur = Duration.zero;
  bool _busy = false;

  // ---- ワイプ（マスク） ----
  late final AnimationController _wipe = AnimationController(vsync: this);
  final Map<int, ui.Image?> _masks = {};
  ui.Image? _wipeMask;
  ui.Image? _wipeBg; // 背景を直接ワイプで出すときの新しい絵
  Color? _wipeColor; // 黒（白）をワイプで出し入れするとき
  bool _wipeOut = false;

  Future<ui.Image?> _mask(int no) async {
    if (_masks.containsKey(no)) return _masks[no];
    ui.Image? im;
    try {
      final b = widget.game.arc('grps')?.read('ef$no.msk');
      final m = b == null ? null : await compute(decodeMask, b);
      if (m != null) {
        final c = Completer<ui.Image>();
        ui.decodeImageFromPixels(m.rgba, m.width, m.height, ui.PixelFormat.rgba8888, c.complete);
        im = await c.future;
      }
    } catch (_) {}
    _masks[no] = im;
    return im;
  }

  Future<void> _runWipe(int ms) async {
    _wipe.duration = Duration(milliseconds: ms < 50 ? 50 : ms);
    await _wipe.forward(from: 0);
  }

  Future<void> _veilTo(double v, int ms) async {
    setState(() {
      _veil = v;
      _veilDur = Duration(milliseconds: ms);
    });
    await Future.delayed(Duration(milliseconds: ms + 16));
  }

  Future<void> _syncVisuals() async {
    final fast = _skip || !Prefs.effects;
    final fxMs = fast ? 0 : eng.fxFrames * frameMs;
    eng.fxFrames = 0;
    final bgChanged = eng.bg != _shownBg;
    final bgFx = eng.bgFx;
    final bgMs = fast ? 0 : (eng.bgFrames > 0 ? eng.bgFrames * frameMs : (fxMs > 0 ? fxMs : 24 * frameMs));
    eng.bgFx = 0;
    final maskNo = eng.bgMask > 0 ? eng.bgMask : eng.fxMask;
    eng.bgMask = 0;
    eng.fxMask = 0;
    final mask = !fast && bgChanged && maskNo > 0 && _bgImg != null ? await _mask(maskNo) : null;

    // 層 10 の重ね絵（視点切り替えの印など、grpo）
    if (eng.overlay != _shownOv) {
      final id = eng.overlay;
      final im = id > 0 ? await images.get('grpo', '${num4(id)}.wcg') : null;
      if (!mounted) return;
      setState(() {
        _shownOv = id;
        _ovImg = im;
        _ovDur = Duration(milliseconds: fast ? 0 : (fxMs > 0 ? fxMs : 16 * frameMs));
      });
    }
    // 新しい絵を先に読み込んでおく
    final bgId = eng.bg;
    final sp = [for (var i = 0; i < 5; i++) eng.sprites[i]];
    final bgF = bgChanged ? images.get('grpe', '${num4(bgId)}.wcg') : Future.value(_bgImg);
    final spF = <Future<ui.Image?>>[];
    for (var i = 0; i < 5; i++) {
      if (sp[i] == _shownSp[i]) {
        spF.add(Future.value(_spImg[i]));
      } else {
        final f = spriteFile(sp[i]);
        spF.add(f == null ? Future.value(null) : images.get(f.$1, f.$2));
      }
    }
    final throughVeil = bgChanged && (bgFx == 2 || bgFx == 3) && _bgImg != null;
    if (throughVeil) {
      _veilColor = bgFx == 3 ? Colors.white : Colors.black;
      if (mask != null) {
        // 黒（白）をマスクの形で被せる
        setState(() {
          _wipeMask = mask;
          _wipeColor = _veilColor;
          _wipeOut = false;
        });
        await _runWipe(bgMs);
        if (!mounted) return;
        setState(() {
          _veil = 1;
          _veilDur = Duration.zero;
          _wipeColor = null;
        });
      } else {
        await _veilTo(1, bgMs);
      }
    }
    final newBg = await bgF;
    final newSp = await Future.wait(spF);
    if (!mounted) return;
    if (!throughVeil && mask != null && newBg != null) {
      // 新しい背景をマスクの形で出す（立ち絵は先に消える）
      setState(() {
        for (var i = 0; i < 5; i++) {
          if (sp[i] == 0) {
            _shownSp[i] = 0;
            _spImg[i] = null;
          }
        }
        _spDur = Duration.zero;
        _wipeMask = mask;
        _wipeBg = newBg;
      });
      await _runWipe(bgMs);
      if (!mounted) return;
      setState(() {
        _bgDur = Duration.zero;
        _spDur = Duration(milliseconds: fxMs);
        _shownBg = bgId;
        _bgImg = newBg;
        _wipeBg = null;
        for (var i = 0; i < 5; i++) {
          _shownSp[i] = sp[i];
          _spImg[i] = newSp[i];
        }
      });
      sound.playBgm(eng.bgm);
      if (eng.seRequest > 0) {
        sound.playSe(eng.seRequest);
        eng.seRequest = 0;
      }
      return;
    }
    setState(() {
      _bgDur = Duration(milliseconds: throughVeil ? 0 : (bgChanged ? (bgFx == 0 ? 0 : bgMs) : fxMs));
      _spDur = Duration(milliseconds: throughVeil ? 0 : (bgChanged && bgFx != 0 ? bgMs : fxMs));
      _shownBg = bgId;
      _bgImg = newBg;
      for (var i = 0; i < 5; i++) {
        _shownSp[i] = sp[i];
        _spImg[i] = newSp[i];
      }
    });
    if (throughVeil) {
      if (!fast) await Future.delayed(const Duration(milliseconds: 15 * frameMs));
      if (mask != null && mounted) {
        // 黒（白）をマスクの形で外す
        setState(() {
          _wipeMask = mask;
          _wipeColor = _veilColor;
          _wipeOut = true;
          _veil = 0;
          _veilDur = Duration.zero;
        });
        await _runWipe(bgMs);
        if (mounted) setState(() => _wipeColor = null);
      } else {
        await _veilTo(0, bgMs);
      }
    }
    sound.playBgm(eng.bgm);
    if (eng.seRequest > 0) {
      sound.playSe(eng.seRequest);
      eng.seRequest = 0;
    }
  }

  Future<void> _advance() async {
    if (_ended || _choice != null || _busy) return;
    _busy = true;
    try {
      for (var hop = 0; hop < 400; hop++) {
        final r = eng.step();
        await _syncVisuals();
        if (!mounted) return;
        if (eng.voiceRequest > 0) {
          if (!_skip) sound.playVoice(eng.voiceRequest);
          eng.voiceRequest = 0;
        }
        if (r is BgHold) {
          if (_skip) continue;
          if (r.voice) {
            await Future.delayed(const Duration(milliseconds: 200));
            final t0 = DateTime.now();
            while (mounted &&
                sound.voice.playing &&
                sound.voice.processingState != ProcessingState.completed &&
                sound.voice.processingState != ProcessingState.idle &&
                DateTime.now().difference(t0).inSeconds < 30) {
              await Future.delayed(const Duration(milliseconds: 100));
            }
          } else {
            await Future.delayed(Duration(milliseconds: r.frames * frameMs));
          }
          if (!mounted) return;
          continue;
        }
        if (r is Line) {
          final key = '${eng.scene}:${r.pos}';
          final wasRead = !_read.add(key);
          if (!wasRead && ++_readDirty >= 30) _saveRead();
          if (_skip && !wasRead && !Prefs.skipUnread) _skip = false; // 未読で止まる
          if (Prefs.voiceStop && r.voice <= 0) sound.stopVoice();
          setState(() {
            if (r.append) {
              _shown = _text.length;
              _text = _text + r.text;
            } else {
              _shown = 0;
              _name = r.name;
              _text = r.text;
              _lastPos = r.pos;
              _color = r.color;
            }
            _log.add((r.name, r.text));
            if (_log.length > 200) _log.removeAt(0);
          });
          _startType();
          final gen = ++_gen;
          if (_skip) {
            sound.stopVoice();
            Future.delayed(const Duration(milliseconds: 45), () {
              if (mounted && gen == _gen && _skip) _advance();
            });
          } else {
            sound.playVoice(r.voice);
            if (_auto) _autoNext(gen, r.voice, r.text.length);
          }
          _saveNow();
          return;
        }
        if (r is ChoiceReq) {
          sound.stopVoice();
          setState(() {
            _choice = r;
            _skip = false;
          });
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
    } finally {
      _busy = false;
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

  // ---- オート・スキップ・既読 ----
  bool _auto = false;
  bool _skip = false;
  bool _color = false;
  int _gen = 0;
  final Set<String> _read = {};
  int _readDirty = 0;

  Future<void> _loadRead() async {
    final l = (await SharedPreferences.getInstance()).getStringList('readlines');
    if (l != null) _read.addAll(l);
  }

  void _saveRead() {
    _readDirty = 0;
    final l = _read.toList();
    SharedPreferences.getInstance().then((sp) => sp.setStringList('readlines', l));
  }

  // ---- 文字送り（メッセージスピード） ----
  int _shown = 1 << 30;
  Timer? _typeT;
  String get _vis => _shown >= _text.length ? _text : _text.substring(0, _shown);

  void _startType() {
    _typeT?.cancel();
    final ms = Prefs.charMs;
    if (_skip || ms <= 0) {
      _shown = _text.length;
      return;
    }
    _typeT = Timer.periodic(Duration(milliseconds: ms), (t) {
      if (!mounted || _shown >= _text.length) {
        t.cancel();
        return;
      }
      setState(() => _shown++);
    });
  }

  /// 文字送りの途中なら全部出して true
  bool _finishType() {
    if (_shown >= _text.length) return false;
    _typeT?.cancel();
    setState(() => _shown = _text.length);
    return true;
  }

  Future<void> _openConfig() async {
    final r = await Navigator.push<String>(
        context, MaterialPageRoute(builder: (_) => ConfigPage(game: widget.game, sound: sound, inGame: true)));
    if (!mounted) return;
    Prefs.applyScreen();
    setState(() {});
    switch (r) {
      case 'save':
        _openSave();
      case 'load':
        _openLoad();
      case 'title':
        Navigator.pop(context);
    }
  }

  Future<void> _autoNext(int gen, int voice, int len) async {
    await Future.delayed(Duration(milliseconds: 400 + len * Prefs.charMs));
    if (voice > 0) {
      // just_audio は鳴り終わっても playing が true のまま（processingState が completed になる）
      final t0 = DateTime.now();
      bool busy() =>
          sound.voice.playing &&
          sound.voice.processingState != ProcessingState.completed &&
          sound.voice.processingState != ProcessingState.idle;
      while (mounted && gen == _gen && busy() && DateTime.now().difference(t0).inSeconds < 60) {
        await Future.delayed(const Duration(milliseconds: 150));
      }
    }
    final ms = (Prefs.autoWait * 1000 + (voice > 0 ? 0 : len * 60)).round();
    await Future.delayed(Duration(milliseconds: ms));
    if (mounted && gen == _gen && _auto && _choice == null) _advance();
  }

  void _toggleAuto() {
    setState(() {
      _auto = !_auto;
      _skip = false;
    });
    if (_auto && !_busy && _choice == null) _autoNext(++_gen, 0, 0);
  }

  void _toggleSkip() {
    setState(() {
      _skip = !_skip;
      _auto = false;
    });
    if (_skip && !_busy && _choice == null) _advance();
  }

  // 操作パネルのボタン: (名前, x, y)
  static const _panelBtns = [
    ('rev', 19.0, 0.0), ('bak', 19.0, 18.0), ('fow', 19.0, 36.0), ('next', 19.0, 54.0),
    ('auto', 19.0, 72.0), ('skip', 0.0, 72.0), ('hide', 0.0, 90.0), ('voc', 19.0, 90.0),
  ];
  String _panelPress = '';

  void _panelTap(Offset p) {
    // 左の縦の溝（slide）は履歴を戻るつまみ → ログを開く
    if (p.dx < 17 && p.dy < 70) {
      _showLog();
      return;
    }
    String? best;
    var bd = 1e9;
    for (final b in _panelBtns) {
      final dx = p.dx - (b.$2 + 8), dy = p.dy - (b.$3 + 8);
      final d = dx * dx + dy * dy;
      if (d < bd) {
        bd = d;
        best = b.$1;
      }
    }
    if (best == null) return;
    setState(() => _panelPress = best!);
    Future.delayed(const Duration(milliseconds: 150), () {
      if (mounted) setState(() => _panelPress = '');
    });
    switch (best) {
      case 'rev':
      case 'bak':
        _showLog();
      case 'fow':
      case 'next':
        if (_finishType()) return;
        if (_auto || _skip) {
          setState(() {
            _auto = false;
            _skip = false;
          });
        }
        _advance();
      case 'auto':
        _toggleAuto();
      case 'skip':
        _toggleSkip();
      case 'hide':
        setState(() => _hideWindow = true);
      case 'voc':
        sound.voice.seek(Duration.zero).then((_) => sound.voice.play());
    }
  }

  Widget _panelImg(String layer, double x, double y) {
    final key = 'compane.lwg#$layer';
    return Positioned(
      left: x,
      top: y,
      child: FutureBuilder<ui.Image?>(
        future: images.get('grps', key),
        initialData: images.peek('grps', key),
        builder: (_, snap) {
          final im = snap.data;
          if (im == null) return const SizedBox.shrink();
          return RawImage(image: im, width: im.width.toDouble(), height: im.height.toDouble());
        },
      ),
    );
  }

  Widget _panel() {
    bool on(String n) => n == _panelPress || (n == 'auto' && _auto) || (n == 'skip' && _skip);
    return Positioned(
      left: 668,
      top: 462,
      width: 44,
      height: 115,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (e) => _panelTap(e.localPosition - const Offset(4, 4)),
        child: Stack(clipBehavior: Clip.none, children: [
          // slide_lev は赤一色の当たり判定用（表示しない）。見えるのは slide（履歴のつまみの溝）
          _panelImg('bg', 11, 7),
          _panelImg('slide', 5, 5),
          for (final b in _panelBtns) _panelImg(on(b.$1) ? '${b.$1}_f' : b.$1, b.$2 + 4, b.$3 + 4),
        ]),
      ),
    );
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

  // 切り替えはフェードで（背景 0.6秒、立ち絵 0.3秒）
  static Widget _fadeLayout(Widget? cur, List<Widget> prev) =>
      Stack(fit: StackFit.expand, children: [...prev, if (cur != null) cur]);

  Widget _stage() {
    final bgIm = _bgImg;
    final children = <Widget>[
      Positioned.fill(child: Container(color: Colors.black)),
      Positioned.fill(
        child: AnimatedSwitcher(
          duration: _bgDur,
          layoutBuilder: _fadeLayout,
          child: bgIm == null
              ? const SizedBox.expand(key: ValueKey('bg-none'))
              : RawImage(key: ObjectKey(bgIm), image: bgIm, fit: BoxFit.cover),
        ),
      ),
      if (_wipeBg != null && _wipeMask != null)
        Positioned.fill(
          child: AnimatedBuilder(
            animation: _wipe,
            builder: (_, __) => CustomPaint(
                painter: WipePainter(mask: _wipeMask!, t: _wipe.value, image: _wipeBg)),
          ),
        ),
    ];
    for (var i = 0; i < 5; i++) {
      final im = _spImg[i];
      children.add(Positioned.fill(
        child: AnimatedSwitcher(
          duration: _spDur,
          layoutBuilder: _fadeLayout,
          child: im == null
              ? SizedBox.expand(key: ValueKey('sp-none-$i'))
              : Stack(key: ObjectKey(im), fit: StackFit.expand, children: [
                  Positioned(
                    left: slotX[i] - im.width / 2,
                    top: stageH / 2 - im.height / 2,
                    width: im.width.toDouble(),
                    height: im.height.toDouble(),
                    child: RawImage(image: im),
                  ),
                ]),
        ),
      ));
    }
    children.add(Positioned.fill(
      child: AnimatedSwitcher(
        duration: _ovDur,
        layoutBuilder: _fadeLayout,
        child: _ovImg == null
            ? const SizedBox.expand(key: ValueKey('ov-none'))
            : RawImage(key: ObjectKey(_ovImg), image: _ovImg, fit: BoxFit.fill),
      ),
    ));
    children.add(Positioned.fill(
      child: IgnorePointer(
        child: AnimatedOpacity(
          opacity: _veil,
          duration: _veilDur,
          child: ColoredBox(color: _veilColor),
        ),
      ),
    ));
    if (_wipeColor != null && _wipeMask != null) {
      children.add(Positioned.fill(
        child: IgnorePointer(
          child: AnimatedBuilder(
            animation: _wipe,
            builder: (_, __) => CustomPaint(
                painter: WipePainter(mask: _wipeMask!, t: _wipe.value, color: _wipeColor, out: _wipeOut)),
          ),
        ),
      ));
    }
    // 文字の窓（原作 0x5a/0x5b/0x60/0x64: 窓 616×158 を (104,426)、文字は +30,+30 の 480×120、24px、白）
    if (!_hideWindow && _veil < 0.5) {
      children.add(Positioned(
        left: 104,
        top: 426,
        width: 616,
        height: 158,
        child: Container(
          padding: const EdgeInsets.fromLTRB(30, 26, 0, 0),
          alignment: Alignment.topLeft,
          decoration: BoxDecoration(
            color: const Color(0xC8101828),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0x887AA0E8), width: 1.5),
          ),
          // 原作 0x5b: 文字は 480×120（24px で1行20字）。右の操作パネルに掛からないよう幅を固定
          child: SizedBox(
            width: 480,
            child: Text(_vis,
                style: TextStyle(
                    fontSize: 24, height: 1.25, color: _color ? const Color(0xFF9FDBFF) : Colors.white)),
          ),
        ),
      ));
      if (_name.isNotEmpty) {
        children.add(Positioned(
          left: 118,
          top: 392,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 3),
            decoration: BoxDecoration(
              color: const Color(0xE03A5BA8),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(_name, style: const TextStyle(fontSize: 20, color: Colors.white)),
          ),
        ));
      }
      // 操作パネル（grps.xfl compane.lwg、原作 0x5d で (672,466)）
      if (_choice == null) children.add(_panel());
    }
    final c = _choice;
    if (c != null) {
      // 選択肢（grps.xfl selmap01.lwg: 見出し (54,128) 569×58、選択肢 (110,187+59k) 580×58、文字は +50,+21）
      children.add(const Positioned.fill(child: ColoredBox(color: Color(0x66000000))));
      if (c.prompt.isNotEmpty) {
        children.add(Positioned(
          left: 54,
          top: 128,
          width: 569,
          height: 58,
          child: Container(
            padding: const EdgeInsets.only(left: 30),
            alignment: Alignment.centerLeft,
            decoration: BoxDecoration(color: const Color(0xD0302040), borderRadius: BorderRadius.circular(8)),
            child: Text(c.prompt, style: const TextStyle(fontSize: 22, color: Colors.white)),
          ),
        ));
      }
      final n = c.options.length;
      for (var i = 0; i < n; i++) {
        final y = n <= 5 ? 187.0 + 59 * i : 130.0 + 470 / n * i;
        children.add(Positioned(
          left: 110,
          top: y,
          width: 580,
          height: n <= 5 ? 56 : 470 / n - 4,
          child: GestureDetector(
            onTap: () => _pick(i),
            child: Container(
              padding: const EdgeInsets.only(left: 50, right: 20),
              alignment: Alignment.centerLeft,
              decoration: BoxDecoration(
                color: const Color(0xE0182238),
                borderRadius: BorderRadius.circular(28),
                border: Border.all(color: const Color(0xAAF0A0C8), width: 2),
              ),
              child: Text(c.options[i],
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 22, color: Colors.white)),
            ),
          ),
        ));
      }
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
              if (_auto || _skip) {
                setState(() {
                  _auto = false;
                  _skip = false;
                });
                _gen++;
                return;
              }
              if (_hideWindow) {
                setState(() => _hideWindow = false);
              } else if (_finishType()) {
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
              icon: const Icon(Icons.save_alt, color: Colors.white54),
              tooltip: 'セーブ',
              onPressed: _openSave,
            ),
            IconButton(
              icon: const Icon(Icons.folder_open, color: Colors.white54),
              tooltip: 'ロード',
              onPressed: _openLoad,
            ),
            IconButton(
              icon: Icon(Icons.play_circle_outline, color: _auto ? Colors.amberAccent : Colors.white54),
              tooltip: 'オート',
              onPressed: _toggleAuto,
            ),
            IconButton(
              icon: Icon(Icons.fast_forward, color: _skip ? Colors.amberAccent : Colors.white54),
              tooltip: 'スキップ',
              onPressed: _toggleSkip,
            ),
            IconButton(
              icon: const Icon(Icons.settings, color: Colors.white54),
              tooltip: '環境設定',
              onPressed: _openConfig,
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

// ---------------- カレンダー（原作の 0520 と同じ絵・配置） ----------------
// 800×600 の画面: 背景 grpo_sys1 230X（月）、上の月タブ 2201〜2208（新しいシーンありは 2211〜）、
// マス 84px（左上 38,60）に grpo_sys2 の「マスの値」番号の絵。
// 日を押すと 3003（暗幕）・3002（台紙）・日付の絵（0530 で求める 24xx）を 200,100 に、
// シーンの題名（grpo_sys3、新規=シーン番号、既読=+5000）を斜めに並べる。
class CalendarPage extends StatefulWidget {
  final Game game;
  final List<int> scenes;
  final int? start;
  final Map<String, dynamic>? save;
  final int? month;
  const CalendarPage({super.key, required this.game, required this.scenes, this.start, this.save, this.month});

  @override
  State<CalendarPage> createState() => _CalendarPageState();
}

class _CalendarPageState extends State<CalendarPage> {
  late final ImageStore images = ImageStore(widget.game, keep: 160);
  late final Sound sound = Sound(widget.game);
  List<int>? _help; // 初めて開いたときの説明（grpe 8004・8005、var7982）

  /// 原作 0520: BGM は BGM鑑賞の鍵の曲（無ければ Track04）、押したら SE 3435、日を開いたら 3434
  Future<void> _music() async {
    final g = await loadGlobals();
    await sound.playBgm(calendarTrack(g));
    if ((g[7982] ?? 0) == 0 && mounted && _help == null) {
      setState(() => _help = [8004, 8005]);
    }
  }
  Map<int, CalMonth> _months = {};
  int _month = 4;
  // 次に進む日（原作 0520: var7973 が月、var7972 がマスの番号 1..42 の7列並び）に grpo_sys1 3004 の印
  int _nextMonth = 0, _nextCell = 0;
  CalDay? _open;
  int _openDate = 0;
  bool _busy = true;

  static const months = [4, 5, 6, 7, 8, 9, 10, 11];
  static const titlePos = [(234.0, 181.0), (286.0, 215.0), (239.0, 257.0), (292.0, 291.0), (244.0, 332.0), (297.0, 367.0), (250.0, 408.0)];

  @override
  void initState() {
    super.initState();
    _landscape();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (widget.save != null) {
        await _playWith(save: widget.save);
      } else if (widget.start != null) {
        await _playWith(scene: widget.start);
      } else if (widget.month != null) {
        _month = widget.month!;
        await _reload();
      } else {
        await _reload(pickMonth: true);
      }
    });
  }

  void _landscape() {
    SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    Prefs.applyScreen();
  }

  @override
  void dispose() {
    sound.dispose();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  Future<void> _reload({bool pickMonth = false}) async {
    final g = await loadGlobals();
    final m = <int, CalMonth>{};
    for (final mo in months) {
      try {
        m[mo] = calendarMonth(widget.game, g, mo);
      } catch (_) {
        m[mo] = CalMonth(mo, const [], const {});
      }
    }
    var month = _month;
    if (pickMonth || (m[month]?.days.isEmpty ?? true)) {
      final i = months.indexWhere((mo) => m[mo]!.anyNew);
      final j = months.lastIndexWhere((mo) => m[mo]!.days.isNotEmpty);
      month = months[i >= 0 ? i : (j >= 0 ? j : 0)];
    }
    if (!mounted) return;
    setState(() {
      _nextMonth = g[7973] ?? 0;
      _nextCell = g[7972] ?? 0;
      _months = m;
      _month = month;
      _open = null;
      _busy = false;
    });
    _music();
  }

  Future<void> _playWith({int? scene, Map<String, dynamic>? save}) async {
    final g = await loadGlobals();
    if (!mounted) return;
    await sound.bgm.stop();
    sound.resetBgm();
    final r = await Navigator.push<Map<String, dynamic>>(
      context,
      MaterialPageRoute(
        builder: (_) => PlayerPage(
            game: widget.game, scene: scene, save: save, scenes: widget.scenes, calendar: true, globals: g),
      ),
    );
    _landscape();
    if (r != null) {
      await _useSlot(r);
      return;
    }
    await _reload();
  }

  /// ロードしたデータを使う（スケジュール帳で保存したものは月を開くだけ、それ以外は続きを遊ぶ）
  Future<void> _useSlot(Map<String, dynamic> r) async {
    await saveGlobals(slotVars(r));
    if (r['view'] == true) {
      _month = (r['month'] as num?)?.toInt() ?? _month;
      _open = null;
      await _reload();
      return;
    }
    if (r['cal'] == true) {
      await _playWith(save: r);
    } else {
      final g = await loadGlobals();
      if (!mounted) return;
      await Navigator.push(context,
          MaterialPageRoute(builder: (_) => PlayerPage(game: widget.game, save: r, scenes: widget.scenes, globals: g)));
      _landscape();
      await _reload();
    }
  }

  Future<void> _calSave() async {
    final g = await loadGlobals();
    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SaveLoadPage(game: widget.game, data: {
          'view': true,
          'cal': true,
          'month': _month,
          'vars': g.map((k, v) => MapEntry(k.toString(), v)),
          'text': '$_month月のスケジュール帳',
        }),
      ),
    );
    _landscape();
  }

  Future<void> _calLoad() async {
    final r = await Navigator.push<Map<String, dynamic>>(
        context, MaterialPageRoute(builder: (_) => SaveLoadPage(game: widget.game)));
    _landscape();
    if (r != null) await _useSlot(r);
  }

  void _tapStage(Offset p) {
    final h = _help;
    if (h != null) {
      sound.playSe(1);
      if (h.length > 1) {
        setState(() => _help = h.sublist(1));
      } else {
        setState(() => _help = null);
        loadGlobals().then((g) {
          g[7982] = 1;
          saveGlobals(g);
        });
      }
      return;
    }
    final open = _open;
    if (open != null) {
      // 題名を押した？（重なっているので、押した高さに一番近いもの）
      int? best;
      var bestD = 1e9;
      for (var i = 0; i < open.scenes.length && i < titlePos.length; i++) {
        final (x, y) = titlePos[i];
        if (p.dx < x || p.dx > x + 280 || p.dy < y || p.dy > y + 80) continue;
        final d = (p.dy - (y + 40)).abs();
        if (d < bestD) {
          bestD = d;
          best = i;
        }
      }
      sound.playSe(3435);
      if (best != null) {
        _playWith(scene: open.scenes[best].scene);
      } else {
        setState(() => _open = null);
      }
      return;
    }
    // 月のタブ
    if (p.dy < 56) {
      for (var i = 0; i < months.length; i++) {
        final x = 22.0 + 64 * i;
        if (p.dx >= x && p.dx < x + 64) {
          final mo = months[i];
          if ((_months[mo]?.days.isNotEmpty ?? false) && mo != _month) {
            sound.playSe(3435);
            setState(() => _month = mo);
          }
          return;
        }
      }
      return;
    }
    // マス
    final col = ((p.dx - 38) / 84).floor();
    final row = ((p.dy - 60) / 84).floor();
    if (col < 0 || col > 6 || row < 0 || row > 5) return;
    final cell = row * 10 + col + 1;
    final m = _months[_month];
    CalDay? d;
    for (final x in m?.days ?? const <CalDay>[]) {
      if (x.cell == cell) d = x;
    }
    if (d == null) return;
    sound.playSe(3434);
    setState(() {
      _open = d;
      _openDate = dateImage(widget.game, _month, cell);
    });
  }

  Widget _pic(String arc, int no, double x, double y, {double opacity = 1}) {
    if (no <= 0) return const SizedBox.shrink();
    final name = '${num4(no)}.wcg';
    return Positioned(
      left: x,
      top: y,
      child: FutureBuilder<ui.Image?>(
        future: images.get(arc, name),
        initialData: images.peek(arc, name),
        builder: (_, snap) {
          final im = snap.data;
          if (im == null) return const SizedBox.shrink();
          return Opacity(
            opacity: opacity,
            child: RawImage(image: im, width: im.width.toDouble(), height: im.height.toDouble()),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final m = _months[_month];
    final open = _open;
    return Scaffold(
      backgroundColor: Colors.black,
      body: _busy
          ? const Center(child: CircularProgressIndicator())
          : Stack(children: [
              Center(
                child: AspectRatio(
                  aspectRatio: stageW / stageH,
                  child: FittedBox(
                    child: SizedBox(
                      width: stageW,
                      height: stageH,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapUp: (e) => _tapStage(e.localPosition),
                        child: ClipRect(
                          child: Stack(children: [
                            _pic('grpo_sys1', 2300 + _month - 3, 0, 0),
                            for (var i = 0; i < months.length; i++)
                              _pic('grpo_sys1', ((_months[months[i]]?.anyNew ?? false) ? 2211 : 2201) + i, 22.0 + 64 * i, 10,
                                  opacity: (_months[months[i]]?.days.isEmpty ?? true)
                                      ? 0.35
                                      : (months[i] == _month ? 1 : 0.8)),
                            if (m != null)
                              for (final e in m.cells.entries)
                                _pic('grpo_sys2', e.value, 38.0 + 84 * (e.key % 10 - 1), 60.0 + 84 * (e.key ~/ 10)),
                            if (m != null &&
                                _nextMonth == _month &&
                                _nextCell > 0 &&
                                (m.cells[(_nextCell - 1) ~/ 7 * 10 + (_nextCell - 1) % 7 + 1] ?? 0) > 0)
                              _pic('grpo_sys1', 3004, 57.0 + 84 * ((_nextCell - 1) % 7), 37.0 + 84 * ((_nextCell - 1) ~/ 7)),
                            if (open != null) ...[
                              _pic('grpo_sys1', 3003, 0, 0),
                              _pic('grpo_sys1', 3002, 200, 100),
                              _pic('grpo_sys1', _openDate, 200, 100),
                              for (var i = 0; i < open.scenes.length && i < titlePos.length; i++)
                                _pic('grpo_sys3', open.scenes[i].scene + (open.scenes[i].isNew ? 0 : 5000),
                                    titlePos[i].$1, titlePos[i].$2),
                            ],
                            if (_help != null) _pic('grpe', _help!.first, 0, 0),
                          ]),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                right: 4,
                top: 4,
                child: Column(children: [
                  IconButton(
                    icon: const Icon(Icons.arrow_back, color: Colors.white70),
                    onPressed: () => Navigator.pop(context),
                  ),
                  if (Prefs.calSave)
                    IconButton(
                      icon: const Icon(Icons.save_alt, color: Colors.white70),
                      tooltip: 'セーブ',
                      onPressed: _calSave,
                    ),
                  if (Prefs.calSave)
                    IconButton(
                      icon: const Icon(Icons.folder_open, color: Colors.white70),
                      tooltip: 'ロード',
                      onPressed: _calLoad,
                    ),
                ]),
              ),
            ]),
    );
  }
}

// ---------------- オープニングムービー ----------------
// mov/0002.mpg（MPEG-1 + MP2）。Android 標準では鳴らないことが多いので media_kit（mpv）で再生。タップで飛ばす。
class MoviePage extends StatefulWidget {
  final String path;
  const MoviePage({super.key, required this.path});
  @override
  State<MoviePage> createState() => _MoviePageState();
}

class _MoviePageState extends State<MoviePage> {
  late final Player player = Player();
  late final VideoController controller = VideoController(player);
  StreamSubscription<bool>? _done;
  bool _closed = false;

  @override
  void initState() {
    super.initState();
    Prefs.applyScreen();
    _done = player.stream.completed.listen((c) {
      if (c) _close();
    });
    player.open(Media(widget.path));
  }

  void _close() {
    if (_closed || !mounted) return;
    _closed = true;
    Navigator.pop(context);
  }

  @override
  void dispose() {
    _done?.cancel();
    player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _close,
        child: Center(
          child: AspectRatio(
            aspectRatio: 4 / 3,
            child: IgnorePointer(child: Video(controller: controller, controls: NoVideoControls)),
          ),
        ),
      ),
    );
  }
}

// ---------------- タイトル画面（原作の 0001 と同じ絵・配置） ----------------
// 背景 grpe 9101（クリア後 9103、途中 9102）、BGM Track03、ボタンは grpo 1〜7（押すと 101〜）を x=471 に縦並び。
class TitleScreen extends StatefulWidget {
  final Game game;
  final bool canLoad;
  final Future<void> Function() onStart;
  final Future<void> Function() onLoad;
  final Future<void> Function() onSettings;
  const TitleScreen(
      {super.key, required this.game, required this.canLoad, required this.onStart, required this.onLoad, required this.onSettings});
  @override
  State<TitleScreen> createState() => _TitleScreenState();
}

class _TitleScreenState extends State<TitleScreen> {
  late final ImageStore images = ImageStore(widget.game, keep: 40);
  late final Sound sound = Sound(widget.game);
  Map<int, int> _g = {};
  int _pressed = 0;
  List<int>? _slides;
  int _slide = 0;
  bool _away = false;
  bool _voices = false; // クリアボイスの画面
  int _voiceOn = 0; // 鳴らしているボタン（101〜116）

  // クリアボイス（原作 0001 の 4620〜）: ボタン 101〜117 = grpo 301〜317（押下 401〜）、
  // 左列 x=478・右列 x=627、y=14+47k。117 は戻る。
  static const voiceOf = {
    101: 99901, 102: 99902, 103: 99903, 104: 99905, 105: 99904, 106: 99906, 107: 99907, 108: 99908,
    109: 99910, 110: 99909, 111: 99911, 112: 99912, 113: 99913, 114: 99914, 115: 99915, 116: 99916,
  };
  (double, double) _voicePos(int id) {
    final k = id - 101;
    return k < 8 ? (478, 14.0 + 47 * k) : (627, 14.0 + 47 * (k - 8));
  }

  // タイトルコール（原作 0001 の 0x42 のボイス番号）
  static const calls = [91830, 91831, 91832, 91833, 91834, 90309, 90310, 90706, 90707, 90708, 90915, 90916, 91279, 91280, 91502, 91503];

  @override
  void initState() {
    super.initState();
    Prefs.applyScreen();
    _enter(first: true);
  }

  Future<void> _enter({bool first = false}) async {
    final g = await loadGlobals();
    if (!mounted) return;
    setState(() {
      _g = g;
      _away = false;
    });
    sound.playBgm(_titleTrack);
    if (first) {
      final i = DateTime.now().microsecondsSinceEpoch % calls.length;
      Future.delayed(const Duration(milliseconds: 700), () {
        if (mounted && !_away) sound.playVoice(calls[i]);
      });
    }
  }

  @override
  void dispose() {
    sound.dispose();
    super.dispose();
  }

  bool get _cleared => (_g[7991] ?? 0) != 0;

  int get _titleTrack => 3;

  int get _bg {
    if (_cleared) return 9103;
    if ((_g[8059] ?? 0) != 0) return 9102;
    return 9101;
  }

  // (層の並び順の番号, 絵, x, y, 動作)
  List<(int, int, double, double, int)> get _buttons => [
        (1, (_g[8001] ?? 0) != 0 ? 11 : 1, 471, 14, 1),
        (2, 2, 471, 83, 2),
        (3, 3, 471, 152, 3),
        (4, 4, 471, 221, 5),
        (5, 5, 471, 290, 0),
        (6, 6, 471, 359, 11),
        if (_cleared) (7, 7, 37, 359, 12),
      ];

  Future<void> _go(Future<void> Function() f) async {
    _away = true;
    sound.stopVoice();
    await sound.bgm.stop();
    sound.resetBgm();
    await f();
    if (mounted) await _enter();
  }

  Future<void> _action(int id) async {
    switch (id) {
      case 1:
        await _go(widget.onStart);
      case 2:
        if (widget.canLoad) await _go(widget.onLoad);
      case 3:
        await _go(widget.onSettings);
      case 5:
        setState(() {
          _slides = [8001, 8002, 8003, if ((_g[7990] ?? 0) != 0) 8007, 8004, 8005, 8006];
          _slide = 0;
        });
      case 11:
        setState(() {
          _slides = [8101, 8102, 8103, 8104, 8105];
          _slide = 0;
        });
      case 0:
        SystemNavigator.pop();
      case 12:
        sound.stopVoice();
        await sound.bgm.stop();
        sound.resetBgm();
        setState(() {
          _voices = true;
          _voiceOn = 0;
        });
    }
  }

  void _tapVoices(Offset p) {
    for (var id = 101; id <= 117; id++) {
      final (x, y) = _voicePos(id);
      if (p.dx >= x && p.dx < x + 145 && p.dy >= y && p.dy < y + 45) {
        if (id == 117) {
          sound.playSe(1);
          sound.stopVoice();
          setState(() {
            _voices = false;
            _voiceOn = 0;
          });
          sound.playBgm(_titleTrack);
        } else {
          setState(() => _voiceOn = id);
          sound.playVoice(voiceOf[id]!);
        }
        return;
      }
    }
  }

  void _tap(Offset p) {
    if (_voices) return _tapVoices(p);
    final sl = _slides;
    if (sl != null) {
      setState(() {
        if (_slide + 1 < sl.length) {
          _slide++;
        } else {
          _slides = null;
        }
      });
      return;
    }
    for (final b in _buttons) {
      if (p.dx >= b.$3 && p.dx < b.$3 + 300 && p.dy >= b.$4 && p.dy < b.$4 + 68) {
        if (b.$5 == 2 && !widget.canLoad) return;
        sound.playSe(1);
        setState(() => _pressed = b.$1);
        Future.delayed(const Duration(milliseconds: 180), () async {
          if (!mounted) return;
          setState(() => _pressed = 0);
          await _action(b.$5);
        });
        return;
      }
    }
  }

  Widget _pic(String arc, int no, double x, double y, {double opacity = 1}) {
    final name = '${num4(no)}.wcg';
    return Positioned(
      left: x,
      top: y,
      child: FutureBuilder<ui.Image?>(
        future: images.get(arc, name),
        initialData: images.peek(arc, name),
        builder: (_, snap) {
          final im = snap.data;
          if (im == null) return const SizedBox.shrink();
          return Opacity(
            opacity: opacity,
            child: RawImage(image: im, width: im.width.toDouble(), height: im.height.toDouble()),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sl = _slides;
    return PopScope(
      canPop: sl == null && !_voices,
      onPopInvokedWithResult: (did, _) {
        if (did) return;
        if (_voices) {
          sound.stopVoice();
          setState(() => _voices = false);
          sound.playBgm(_titleTrack);
        }
        setState(() => _slides = null);
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Center(
          child: AspectRatio(
            aspectRatio: stageW / stageH,
            child: FittedBox(
              child: SizedBox(
                width: stageW,
                height: stageH,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (e) => _tap(e.localPosition),
                  child: ClipRect(
                    child: Stack(children: [
                      _pic('grpe', _bg, 0, 0),
                      if (_voices)
                        for (var id = 101; id <= 117; id++)
                          _pic('grpo', (_voiceOn == id ? 400 : 300) + id - 100, _voicePos(id).$1, _voicePos(id).$2)
                      else
                        for (final b in _buttons)
                          _pic('grpo', _pressed == b.$1 ? b.$2 + 100 : b.$2, b.$3, b.$4,
                              opacity: b.$5 == 2 && !widget.canLoad ? 0.45 : 1),
                      if (sl != null) Positioned.fill(child: _slideView('grpe', sl[_slide])),
                    ]),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _slideView(String arc, int no) => Stack(children: [
        const Positioned.fill(child: ColoredBox(color: Colors.black)),
        _pic(arc, no, 0, 0),
      ]);
}

// ---------------- セーブ／ロード（原作の grps.xfl savescrn.lwg と同じ絵・配置） ----------------
// 1ページ10枠（左右5段、274×86）、ページは 1〜10（dat_no.wcg の数字）、最後に保存した枠に New。
const slotCount = 100;

Future<Map<int, Map<String, dynamic>>> loadSlots() async {
  final sp = await SharedPreferences.getInstance();
  final out = <int, Map<String, dynamic>>{};
  for (var i = 0; i < slotCount; i++) {
    final s = sp.getString('slot_$i');
    if (s == null) continue;
    try {
      out[i] = jsonDecode(s) as Map<String, dynamic>;
    } catch (_) {}
  }
  return out;
}

Future<bool> hasAnySlot() async {
  final sp = await SharedPreferences.getInstance();
  for (var i = 0; i < slotCount; i++) {
    if (sp.containsKey('slot_$i')) return true;
  }
  return false;
}

Future<void> writeSlot(int i, Map<String, dynamic> data) async {
  final sp = await SharedPreferences.getInstance();
  await sp.setString('slot_$i', jsonEncode({...data, 'time': DateTime.now().toIso8601String()}));
  await sp.setInt('slot_last', i);
}

class SaveLoadPage extends StatefulWidget {
  final Game game;
  /// セーブするデータ（null ならロード画面）
  final Map<String, dynamic>? data;
  /// ロード画面で「前回の続きから」を出すときの自動保存
  final Map<String, dynamic>? resume;
  const SaveLoadPage({super.key, required this.game, this.data, this.resume});
  @override
  State<SaveLoadPage> createState() => _SaveLoadPageState();
}

class _SaveLoadPageState extends State<SaveLoadPage> {
  late final ImageStore images = ImageStore(widget.game, keep: 40);
  late final Sound sound = Sound(widget.game);
  Map<int, Map<String, dynamic>> _slots = {};
  int _last = -1;
  int _page = 0;
  int _flash = -1;
  String _pressed = '';

  bool get _save => widget.data != null;

  static const lwg = 'savescrn.lwg';
  static const slotW = 274.0, slotH = 86.0;

  @override
  void initState() {
    super.initState();
    Prefs.applyScreen();
    _reload();
  }

  @override
  void dispose() {
    sound.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final s = await loadSlots();
    final last = (await SharedPreferences.getInstance()).getInt('slot_last') ?? -1;
    if (!mounted) return;
    setState(() {
      _slots = s;
      _last = last;
    });
  }

  (double, double) _slotPos(int k) => k < 5 ? (100, 73.0 + 91 * k) : (430, 73.0 + 91 * (k - 5));

  Future<bool> _ask(String msg, String ok) async {
    final r = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Text(msg),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('いいえ')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(ok)),
        ],
      ),
    );
    return r == true;
  }

  Future<void> _tapSlot(int i) async {
    final cur = _slots[i];
    if (_save) {
      if (cur != null && !await _ask('No.${i + 1} に上書きしますか？', '上書き')) return;
      sound.playSe(1);
      setState(() => _flash = i);
      await writeSlot(i, widget.data!);
      await _reload();
      await Future.delayed(const Duration(milliseconds: 350));
      if (mounted) setState(() => _flash = -1);
    } else {
      if (cur == null) return;
      sound.playSe(1);
      setState(() => _flash = i);
      await Future.delayed(const Duration(milliseconds: 200));
      if (mounted) Navigator.pop(context, cur);
    }
  }

  void _press(String b, VoidCallback f) {
    setState(() => _pressed = b);
    sound.playSe(1);
    Future.delayed(const Duration(milliseconds: 150), () {
      if (!mounted) return;
      setState(() => _pressed = '');
      f();
    });
  }

  void _tap(Offset p) {
    for (var k = 0; k < 10; k++) {
      final (x, y) = _slotPos(k);
      if (p.dx >= x && p.dx < x + slotW && p.dy >= y && p.dy < y + slotH) {
        _tapSlot(_page * 10 + k);
        return;
      }
    }
    if (p.dy >= 520 && p.dy < 585) {
      if (p.dx >= 330 && p.dx < 375) return _press('prev', () => setState(() => _page = (_page + 9) % 10));
      if (p.dx >= 418 && p.dx < 468) return _press('next', () => setState(() => _page = (_page + 1) % 10));
      if (p.dx >= 680 && p.dx < 780) return _press('exit', () => Navigator.pop(context));
    }
  }

  Widget _layer(String name, double x, double y) {
    final key = '$lwg#$name';
    return Positioned(
      left: x,
      top: y,
      child: FutureBuilder<ui.Image?>(
        future: images.get('grps', key),
        initialData: images.peek('grps', key),
        builder: (_, snap) {
          final im = snap.data;
          if (im == null) return const SizedBox.shrink();
          return RawImage(image: im, width: im.width.toDouble(), height: im.height.toDouble());
        },
      ),
    );
  }

  /// 絵の一部（src）を w×h で描く
  Widget _crop(String arc, String name, Rect src, double w, double h) {
    return FutureBuilder<ui.Image?>(
      future: images.get(arc, name),
      initialData: images.peek(arc, name),
      builder: (_, snap) {
        final im = snap.data;
        if (im == null) return SizedBox(width: w, height: h);
        return CustomPaint(size: Size(w, h), painter: _RectPainter(im, src));
      },
    );
  }

  String _when(String? iso) {
    final t = iso == null ? null : DateTime.tryParse(iso);
    if (t == null) return '';
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.year}/${two(t.month)}/${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
  }

  Widget _slot(int k) {
    final i = _page * 10 + k;
    final (x, y) = _slotPos(k);
    final d = _slots[i];
    final ink = _save ? const Color(0xFF6A3048) : const Color(0xFF243A5C);
    Widget? thumb;
    if (d != null) {
      if (d['view'] == true) {
        final m = (d['month'] as num?)?.toInt() ?? 4;
        thumb = _crop('grpo_sys1', '${num4(2300 + m - 3)}.wcg', const Rect.fromLTWH(0, 0, 800, 600), 104, 78);
      } else {
        final bg = (d['bg'] as num?)?.toInt() ?? 0;
        thumb = bg > 0
            ? _crop('grpe', '${num4(bg)}.wcg', const Rect.fromLTWH(0, 0, 800, 600), 104, 78)
            : const ColoredBox(color: Colors.black);
      }
    }
    final text = d == null ? '' : (d['text'] ?? '').toString().replaceAll('\n', '');
    return Positioned(
      left: x,
      top: y,
      width: slotW,
      height: slotH,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        decoration: BoxDecoration(
          color: _flash == i ? Colors.white.withValues(alpha: 0.45) : Colors.transparent,
          border: _flash == i ? Border.all(color: ink, width: 2) : null,
        ),
        child: Stack(children: [
          Positioned(
            left: 6,
            top: 4,
            child: Text('No.${(i + 1).toString().padLeft(3, '0')}',
                style: TextStyle(fontSize: 12, color: ink, fontWeight: FontWeight.bold)),
          ),
          if (d == null)
            Positioned.fill(
              child: Center(
                child: Text('― NO DATA ―', style: TextStyle(fontSize: 14, color: ink.withValues(alpha: 0.55))),
              ),
            )
          else ...[
            Positioned(left: 6, top: 21, width: 88, height: 61, child: ClipRect(child: FittedBox(fit: BoxFit.cover, child: thumb))),
            Positioned(
              left: 100,
              top: 4,
              child: Text(_when(d['time']?.toString()), style: TextStyle(fontSize: 11, color: ink)),
            ),
            Positioned(
              left: 100,
              top: 22,
              right: 6,
              bottom: 4,
              child: Text(text,
                  maxLines: 3, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, height: 1.25, color: ink)),
            ),
            if (i == _last)
              Positioned(
                right: 4,
                top: 2,
                child: _crop('grps', 'dat_new.wcg', const Rect.fromLTWH(0, 0, 50, 24), 40, 19),
              ),
          ],
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final res = widget.resume;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Center(
        child: AspectRatio(
          aspectRatio: stageW / stageH,
          child: FittedBox(
            child: SizedBox(
              width: stageW,
              height: stageH,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: (e) => _tap(e.localPosition),
                child: ClipRect(
                  child: Stack(children: [
                    _layer(_save ? 'bg_save' : 'bg_load', 0, 0),
                    for (var k = 0; k < 10; k++) _slot(k),
                    _layer(_pressed == 'prev' ? 'prev_f' : 'prev', 339, 536),
                    _layer('number', 373, 531),
                    Positioned(
                      left: 373,
                      top: 531,
                      width: 44,
                      height: 44,
                      child: Center(
                        child: _crop('grps', 'dat_no.wcg', Rect.fromLTWH(0, 34.0 * _page, 38, 34), 26, 23),
                      ),
                    ),
                    _layer(_pressed == 'next' ? 'next_f' : 'next', 425, 536),
                    _layer(_pressed == 'exit' ? 'exit_f' : 'exit', 688, 535),
                    if (!_save && res != null)
                      Positioned(
                        left: 100,
                        top: 540,
                        child: GestureDetector(
                          onTap: () => Navigator.pop(context, res),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.7),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: const Text('前回の続きから', style: TextStyle(fontSize: 15, color: Color(0xFF243A5C))),
                          ),
                        ),
                      ),
                  ]),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RectPainter extends CustomPainter {
  final ui.Image image;
  final Rect src;
  _RectPainter(this.image, this.src);
  @override
  void paint(Canvas c, Size s) {
    final r = Rect.fromLTWH(src.left, src.top, src.width.clamp(0, image.width - src.left).toDouble(),
        src.height.clamp(0, image.height - src.top).toDouble());
    c.drawImageRect(image, r, Offset.zero & s, Paint()..filterQuality = FilterQuality.medium);
  }

  @override
  bool shouldRepaint(_RectPainter o) => o.image != image || o.src != src;
}

Map<int, int> slotVars(Map<String, dynamic> r) => ((r['vars'] as Map?) ?? {})
    .map((k, v) => MapEntry(int.parse(k.toString()), (v as num).toInt()));

// ---------------- BGM鑑賞（原作の 0401 と同じ絵・配置） ----------------
// 台紙 grpo_sys1 9001 を x=100 に、曲名 9201〜9215（選択中 9301〜）を x=206, y=62+28(i-1) に。
// 13 曲目は var8048、14・15 曲目はクリア（var7990）で出る。出ていない曲は 9216（線）。
// ボタン 68×68: 停止 9011(226,509) 前 9012(296,509) 再生 9013(366,509) 次 9014(436,509) 鍵 9015(506,509)
// （押している／動作中は 91xx）、電源 9002(630,460) で戻る。鍵は var7987 に曲を覚えさせ、9004 を曲名の左(178)に出す。
const musicTracks = [21, 22, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 23, 24];

class MusicRoomPage extends StatefulWidget {
  final Game game;
  const MusicRoomPage({super.key, required this.game});
  @override
  State<MusicRoomPage> createState() => _MusicRoomPageState();
}

class _MusicRoomPageState extends State<MusicRoomPage> {
  late final ImageStore images = ImageStore(widget.game, keep: 50);
  late final Sound sound = Sound(widget.game);
  Map<int, int> _g = {};
  int _sel = 0; // 1〜15
  bool _playing = false;
  String _flash = '';

  @override
  void initState() {
    super.initState();
    SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    Prefs.applyScreen();
    loadGlobals().then((g) {
      if (mounted) setState(() => _g = g);
    });
  }

  @override
  void dispose() {
    sound.dispose();
    super.dispose();
  }

  bool _open(int i) {
    if (i == 13) return (_g[8048] ?? 0) != 0;
    if (i == 14 || i == 15) return (_g[7990] ?? 0) != 0;
    return i >= 1 && i <= 15;
  }

  Future<void> _play(int i) async {
    if (!_open(i)) return;
    setState(() {
      _sel = i;
      _playing = true;
    });
    sound.resetBgm();
    await sound.playBgm(musicTracks[i - 1]);
  }

  Future<void> _stop() async {
    setState(() => _playing = false);
    await sound.bgm.stop();
    sound.resetBgm();
  }

  void _step(int d) {
    var i = _sel == 0 ? (d > 0 ? 0 : 1) : _sel;
    for (var n = 0; n < 15; n++) {
      i = (i - 1 + d + 15) % 15 + 1;
      if (_open(i)) {
        _play(i);
        return;
      }
    }
  }

  Future<void> _key() async {
    if (_sel == 0) return;
    final g = await loadGlobals();
    if ((g[7987] ?? 0) == _sel) {
      g.remove(7987);
    } else {
      g[7987] = _sel;
    }
    await saveGlobals(g);
    if (mounted) setState(() => _g = g);
  }

  void _btn(String b, VoidCallback f) {
    setState(() => _flash = b);
    Future.delayed(const Duration(milliseconds: 180), () {
      if (mounted) setState(() => _flash = '');
    });
    f();
  }

  void _tap(Offset p) {
    // 曲名
    if (p.dx >= 178 && p.dx < 614 && p.dy >= 62 && p.dy < 62 + 28 * 15) {
      final i = ((p.dy - 62) ~/ 28) + 1;
      if (_open(i)) _play(i);
      return;
    }
    bool hit(double x, double y, double w, double h) => p.dx >= x && p.dx < x + w && p.dy >= y && p.dy < y + h;
    if (hit(226, 509, 68, 68)) return _btn('stop', _stop);
    if (hit(296, 509, 68, 68)) return _btn('prev', () => _step(-1));
    if (hit(366, 509, 68, 68)) return _btn('play', () => _play(_sel == 0 ? 1 : _sel));
    if (hit(436, 509, 68, 68)) return _btn('next', () => _step(1));
    if (hit(506, 509, 68, 68)) return _btn('key', _key);
    if (hit(620, 450, 50, 120)) Navigator.pop(context);
  }

  Widget _pic(int no, double x, double y) {
    final name = '${num4(no)}.wcg';
    return Positioned(
      left: x,
      top: y,
      child: FutureBuilder<ui.Image?>(
        future: images.get('grpo_sys1', name),
        initialData: images.peek('grpo_sys1', name),
        builder: (_, snap) {
          final im = snap.data;
          if (im == null) return const SizedBox.shrink();
          return RawImage(image: im, width: im.width.toDouble(), height: im.height.toDouble());
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final key = _g[7987] ?? 0;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Center(
        child: AspectRatio(
          aspectRatio: stageW / stageH,
          child: FittedBox(
            child: SizedBox(
              width: stageW,
              height: stageH,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: (e) => _tap(e.localPosition),
                child: ClipRect(
                  child: Stack(children: [
                    _pic(9001, 100, 0),
                    for (var i = 1; i <= 15; i++)
                      _open(i)
                          ? _pic((_sel == i ? 9300 : 9200) + i, 206, 62.0 + 28 * (i - 1))
                          : _pic(9216, 206, 62.0 + 28 * (i - 1)),
                    if (key >= 1 && key <= 15) _pic(9004, 178, 62.0 + 28 * (key - 1)),
                    _pic(!_playing || _flash == 'stop' ? 9111 : 9011, 226, 509),
                    _pic(_flash == 'prev' ? 9112 : 9012, 296, 509),
                    _pic(_playing ? 9113 : 9013, 366, 509),
                    _pic(_flash == 'next' ? 9114 : 9014, 436, 509),
                    _pic(_sel != 0 && key == _sel ? 9115 : 9015, 506, 509),
                    _pic(9002, 630, 460),
                  ]),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// マスクの濃さが t まで来たところだけ image（または color）を描く。out = true なら逆（消えていく）。
class WipePainter extends CustomPainter {
  final ui.Image mask;
  final double t;
  final ui.Image? image;
  final Color? color;
  final bool out;
  WipePainter({required this.mask, required this.t, this.image, this.color, this.out = false});

  static const soft = 24.0; // 境目のぼかし（濃さの段数）

  @override
  void paint(Canvas c, Size s) {
    final r = Offset.zero & s;
    c.saveLayer(r, Paint());
    final im = image;
    if (im != null) {
      c.drawImageRect(im, Rect.fromLTWH(0, 0, im.width.toDouble(), im.height.toDouble()), r, Paint());
    } else {
      c.drawRect(r, Paint()..color = color ?? Colors.black);
    }
    // 出す: alpha = k(T − 濃さ)、消す: alpha = 255 − k(T − 濃さ)
    const k = 255 / soft;
    final tt = t * (255 + soft);
    final m = out
        ? <double>[0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, k, 0, 0, 0, 255 - k * tt]
        : <double>[0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, -k, 0, 0, 0, k * tt];
    c.drawImageRect(
      mask,
      Rect.fromLTWH(0, 0, mask.width.toDouble(), mask.height.toDouble()),
      r,
      Paint()
        ..blendMode = BlendMode.dstIn
        ..colorFilter = ColorFilter.matrix(m),
    );
    c.restore();
  }

  @override
  bool shouldRepaint(WipePainter o) => o.t != t || o.mask != mask || o.image != image || o.color != color || o.out != out;
}

int calendarTrack(Map<int, int> g) {
  final k = g[7987] ?? 0;
  if (k >= 3 && k <= 13) return k;
  if (k == 1) return 21;
  if (k == 2) return 22;
  if (k == 14 || k == 15) return 23;
  return 4;
}

/// 音量とオートの速さ
class SettingsPanel extends StatefulWidget {
  const SettingsPanel({super.key});
  @override
  State<SettingsPanel> createState() => _SettingsPanelState();
}

class _SettingsPanelState extends State<SettingsPanel> {
  Widget _row(String label, double v, double min, double max, String Function(double) show, ValueChanged<double> f) {
    return Row(children: [
      SizedBox(width: 110, child: Text(label)),
      Expanded(
        child: Slider(
          value: v.clamp(min, max),
          min: min,
          max: max,
          onChanged: (x) => setState(() => f(x)),
          onChangeEnd: (_) => Prefs.save(),
        ),
      ),
      SizedBox(width: 56, child: Text(show(v), textAlign: TextAlign.right)),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    String pct(double v) => '${(v * 100).round()}%';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('音量・オート', style: TextStyle(color: Colors.white70)),
        _row('BGM', Prefs.bgm, 0, 1, pct, (x) => Prefs.bgm = x),
        _row('効果音', Prefs.se, 0, 1, pct, (x) => Prefs.se = x),
        _row('ボイス', Prefs.voice, 0, 1, pct, (x) => Prefs.voice = x),
        _row('オートの待ち', Prefs.autoWait, 0.3, 4, (v) => '${v.toStringAsFixed(1)}秒', (x) => Prefs.autoWait = x),
      ]),
    );
  }
}

// ---------------- 環境設定（原作の grps.xfl confscrn.lwg の絵と配置） ----------------
// 行: スクリーンモード(77) / 音楽(117) / 効果音(157) / ボイス(197) / 画像効果・ボイス停止(237) /
// メッセージスピード(277) / メッセージスキップ(317) / オートスピード(352) / フォント(394) / スケジュール帳セーブ(437)
// 下: ゲームに戻る・セーブ・タイトルに戻る・ロード・ゲーム終了。選ばれている方は _f の絵。
class ConfigPage extends StatefulWidget {
  final Game game;
  final Sound? sound; // 遊んでいる最中の音（BGM テスト中は止める）
  final bool inGame;
  const ConfigPage({super.key, required this.game, this.sound, this.inGame = false});
  @override
  State<ConfigPage> createState() => _ConfigPageState();
}

class _ConfigPageState extends State<ConfigPage> {
  static const lwg = 'confscrn.lwg';
  late final ImageStore images = ImageStore(widget.game, keep: 90);
  late final Sound _snd = Sound(widget.game);
  final Map<String, Offset> _pos = {};
  final Map<String, ui.Image> _im = {};
  bool _ready = false;
  String _press = '';
  bool _bgmTest = false;
  String? _drag;

  // 択一の組: 層の名前の並びと、今どれが選ばれているか
  List<(List<String>, int Function(), void Function(int))> get _groups => [
        (['scm_wnd', 'scm_ful'], () => Prefs.full ? 1 : 0, (i) => Prefs.full = i == 1),
        (['bgr_off', 'bgr_on'], () => Prefs.silent ? 1 : 0, (i) => Prefs.silent = i == 1),
        (['bgm_on', 'bgm_off'], () => Prefs.bgmOn ? 0 : 1, (i) => Prefs.bgmOn = i == 0),
        (['sef_on', 'sef_off'], () => Prefs.seOn ? 0 : 1, (i) => Prefs.seOn = i == 0),
        (['voc_on', 'voc_off'], () => Prefs.voiceOn ? 0 : 1, (i) => Prefs.voiceOn = i == 0),
        (['gef_on', 'gef_off'], () => Prefs.effects ? 0 : 1, (i) => Prefs.effects = i == 0),
        (['vocst_off', 'vocst_on'], () => Prefs.voiceStop ? 1 : 0, (i) => Prefs.voiceStop = i == 1),
        (['msp_slw', 'msp_nom', 'msp_now'], () => Prefs.msgSpeed, (i) => Prefs.msgSpeed = i),
        (['msk_on', 'msk_off'], () => Prefs.skipUnread ? 0 : 1, (i) => Prefs.skipUnread = i == 0),
        (['ex00_1', 'ex00_0'], () => Prefs.calSave ? 0 : 1, (i) => Prefs.calSave = i == 0),
      ];

  // つまみ: (溝の層, つまみの層, 値 0..1 の読み書き)
  List<(String, String, double Function(), void Function(double))> get _sliders => [
        ('bgm_lev', 'bgm_vol', () => Prefs.bgm, (v) => Prefs.bgm = v),
        ('sef_lev', 'sef_vol', () => Prefs.se, (v) => Prefs.se = v),
        ('voc_lev', 'voc_vol', () => Prefs.voice, (v) => Prefs.voice = v),
        // オートスピード: 左が Quick
        ('auto_lev', 'auto_vol', () => ((Prefs.autoWait - 0.3) / 3.7).clamp(0.0, 1.0),
            (v) => Prefs.autoWait = 0.3 + v * 3.7),
      ];

  static const _buttons = ['bgm_test', 'sef_test', 'voc_test', 'font', 'close', 'save', 'title', 'load', 'exit'];
  static const _gameOnly = {'save', 'title', 'load'};

  @override
  void initState() {
    super.initState();
    SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    Prefs.applyScreen();
    _load();
  }

  Future<void> _load() async {
    final all = widget.game.arc('grps')?.read(lwg);
    if (all == null) {
      setState(() => _ready = true);
      return;
    }
    final ls = lwgLayers(all).where((l) => l.name != 'fontwnd').toList();
    for (final l in ls) {
      _pos[l.name] = Offset(l.x.toDouble(), l.y.toDouble());
    }
    await Future.wait(ls.map((l) async {
      final im = await images.get('grps', '$lwg#${l.name}');
      if (im != null) _im[l.name] = im;
    }));
    if (mounted) setState(() => _ready = true);
  }

  @override
  void dispose() {
    Prefs.save();
    _snd.dispose();
    if (_bgmTest) widget.sound?.resumeBgm();
    super.dispose();
  }

  Rect? _rect(String n) {
    final im = _im[n], p = _pos[n];
    if (im == null || p == null) return null;
    return Rect.fromLTWH(p.dx, p.dy, im.width.toDouble(), im.height.toDouble());
  }

  void _changed() {
    Sound.applyAll();
    Prefs.save();
    setState(() {});
  }

  void _setSlider(String lev, Offset p) {
    for (final s in _sliders) {
      if (s.$1 != lev) continue;
      final r = _rect(s.$1), k = _im[s.$2];
      if (r == null) return;
      final kw = k?.width.toDouble() ?? 0;
      final v = ((p.dx - r.left - kw / 2) / (r.width - kw)).clamp(0.0, 1.0);
      s.$4(v);
      _changed();
    }
  }

  String? _sliderAt(Offset p) {
    for (final s in _sliders) {
      final r = _rect(s.$1);
      if (r != null && r.inflate(8).contains(p)) return s.$1;
    }
    return null;
  }

  void _tap(Offset p) {
    final sl = _sliderAt(p);
    if (sl != null) return _setSlider(sl, p);
    for (final g in _groups) {
      for (var i = 0; i < g.$1.length; i++) {
        final r = _rect(g.$1[i]);
        if (r != null && r.inflate(4).contains(p)) {
          g.$3(i);
          if (g.$1[i].startsWith('scm')) Prefs.applyScreen();
          _snd.playSe(3435);
          _changed();
          return;
        }
      }
    }
    for (final b in _buttons) {
      final r = _rect(b);
      if (r == null || !r.inflate(4).contains(p)) continue;
      if (_gameOnly.contains(b) && !widget.inGame) return;
      setState(() => _press = b);
      Future.delayed(const Duration(milliseconds: 160), () {
        if (mounted) setState(() => _press = '');
      });
      _button(b);
      return;
    }
  }

  Future<void> _button(String b) async {
    switch (b) {
      case 'bgm_test':
        _bgmTest = !_bgmTest;
        if (_bgmTest) {
          widget.sound?.bgm.pause();
          _snd.resetBgm();
          _snd.playBgm(3);
        } else {
          _snd.playBgm(0);
          widget.sound?.resumeBgm();
        }
      case 'sef_test':
        _snd.playSe(3434);
      case 'voc_test':
        _snd.playVoice(99901);
      case 'font':
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('フォントは変えられません')));
      case 'close':
        Navigator.pop(context);
      case 'save':
      case 'load':
      case 'title':
        await Future.delayed(const Duration(milliseconds: 120));
        if (mounted) Navigator.pop(context, b);
      case 'exit':
        SystemNavigator.pop();
    }
  }

  Widget _layer(String n, {double opacity = 1}) {
    final im = _im[n], p = _pos[n];
    if (im == null || p == null) return const SizedBox.shrink();
    return Positioned(
      left: p.dx,
      top: p.dy,
      child: Opacity(
        opacity: opacity,
        child: RawImage(image: im, width: im.width.toDouble(), height: im.height.toDouble()),
      ),
    );
  }

  Widget _stage() {
    final ch = <Widget>[_layer('bg')];
    for (final g in _groups) {
      final sel = g.$2();
      for (var i = 0; i < g.$1.length; i++) {
        ch.add(_layer(i == sel ? '${g.$1[i]}_f' : g.$1[i]));
      }
    }
    for (final s in _sliders) {
      ch.add(_layer(s.$1));
      final r = _rect(s.$1), k = _im[s.$2], p = _pos[s.$2];
      if (r != null && k != null && p != null) {
        final x = r.left + (r.width - k.width) * s.$3().clamp(0.0, 1.0);
        ch.add(Positioned(
            left: x,
            top: p.dy,
            child: RawImage(image: k, width: k.width.toDouble(), height: k.height.toDouble())));
      }
    }
    ch.add(_layer('font_txt'));
    for (final b in _buttons) {
      final on = b == _press || (b == 'bgm_test' && _bgmTest);
      ch.add(_layer(on ? '${b}_f' : b, opacity: _gameOnly.contains(b) && !widget.inGame ? 0.4 : 1));
    }
    return SizedBox(
      width: 800,
      height: 600,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (e) => _tap(e.localPosition),
        onHorizontalDragStart: (e) => _drag = _sliderAt(e.localPosition),
        onHorizontalDragUpdate: (e) {
          if (_drag != null) _setSlider(_drag!, e.localPosition);
        },
        onHorizontalDragEnd: (_) => _drag = null,
        child: Stack(clipBehavior: Clip.hardEdge, children: ch),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: !_ready
          ? const Center(child: CircularProgressIndicator())
          : _im.isEmpty
              ? Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Text('設定画面の絵（grps.xfl confscrn.lwg）が読めませんでした'),
                    TextButton(onPressed: () => Navigator.pop(context), child: const Text('戻る')),
                  ]),
                )
              : Center(child: AspectRatio(aspectRatio: 4 / 3, child: FittedBox(child: _stage()))),
    );
  }
}
