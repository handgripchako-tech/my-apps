// MUSIC - test-server 音楽プレーヤー (Flutter / just_audio / audio_service)
// サーバー側は music.py の /music/api/* を使う。リストはスマホ側が正で、サーバーの state.json は控え。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:http/http.dart' as http;
import 'net.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'lufs.dart';
import 'pmd.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:typed_data' as vz_td;

// ------------------------------------------------------------ 設定・配色
const String kDefaultBase = 'https://test-server.tail71fb16.ts.net';
const String kMono = 'monospace';
const double kRow = 46.0;
/// 全リストをまとめた仮のリストのID（保存はしない）
const String kAllId = '*all*';
/// 全リストの絞り込みに出す曲の種類（この順に並べる）
const Map<String, String> kKindNames = {
  'audio': '音声',
  'pmd': 'PMD',
  'pc98': 'PC98他',
  'midi': 'MIDI',
  'nes': 'ファミコン',
  'spc': 'スーファミ',
  'gba': 'GBA',
  'ps': 'PS',
};

const Color kBg = Color(0xFF000000);
const Color kLine = Color(0xFFC8C8C8);
const Color kYellow = Color(0xFFFFE600);
const Color kCyan = Color(0xFF00E5E5);
const Color kGreen = Color(0xFF39FF39);
const Color kDirBlue = Color(0xFF5FA8FF); // ls の ディレクトリ色
const Color kPrompt = Color(0xFF2FBF2F); // プロンプトの緑
const Color kRed = Color(0xFFFF4040);
const Color kBtn = Color(0xFFB4B4B4);
const Color kTxt = Color(0xFFF2F2F2);
const Color kMut = Color(0xFF9A9A9A);

final GlobalKey<ScaffoldMessengerState> msgKey =
    GlobalKey<ScaffoldMessengerState>();

void toast(String m) {
  final st = msgKey.currentState;
  if (st == null) return;
  st.hideCurrentSnackBar();
  st.showSnackBar(SnackBar(
    content: Text(m, style: const TextStyle(fontFamily: kMono, color: kTxt)),
    duration: const Duration(milliseconds: 1800),
    backgroundColor: const Color(0xFF262626),
    behavior: SnackBarBehavior.floating,
  ));
}

// ------------------------------------------------------------ モデル
int _uidN = 0;
final Random _rnd = Random();
String _uid() =>
    '${(_uidN++).toRadixString(36)}${_rnd.nextInt(1 << 30).toRadixString(36)}';

// 保存ファイルの名前用の短いハッシュ (曲ごとに固定)
String _hash(String s) {
  var a = 0x811c9dc5;
  var b = 0x9747b28c;
  for (final x in utf8.encode(s)) {
    a = ((a ^ x) * 0x01000193) & 0xFFFFFFFF;
    b = ((b ^ (x + 31)) * 0x01000193) & 0xFFFFFFFF;
  }
  return a.toRadixString(16).padLeft(8, '0') + b.toRadixString(16).padLeft(8, '0');
}

String _stem(String path) {
  final n = path.split('/').last;
  final i = n.lastIndexOf('.');
  return i > 0 ? n.substring(0, i) : n;
}

String _fmt(Duration d) {
  final s = d.inSeconds;
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

class Item {
  final String u;
  final String p;
  final String? m;
  final String t;
  double? l; // スマホ内の曲の音量(LUFS)。サーバーで測ってもらった値
  final String? f; // 同じ曲かどうかの目印（ファイル名＋サイズ）。パスが変わっても同じ
  Item({required this.u, required this.p, this.m, required this.t, this.l, this.f});

  // 重複チェック用の目印。どれか1つでも同じなら「同じ曲」とみなす
  List<String> get dupKeys {
    final k = <String>[];
    if (isPhone) {
      // スマホ内の曲は「元のファイル名＋サイズ」から名前を決めているので、拡張子を除いた名前で比べる
      final fn = p.substring(6);
      final dot = fn.lastIndexOf('.');
      k.add('L:${dot > 0 ? fn.substring(0, dot) : fn}');
    } else {
      k.add('S:$p|${m ?? ''}');
    }
    if (f != null && f!.isNotEmpty) k.add('F:$f');
    return k;
  }

  // サーバー上の同じ曲なら同じキー (スマホ保存の識別に使う)
  late final String key = _hash('$p|${m ?? ''}');

  // スマホ内のファイルから追加した曲 (サーバーには無い)
  bool get isPhone => p.startsWith('local:');

  factory Item.fromJson(Map<String, dynamic> j) => Item(
        u: (j['u'] ?? _uid()).toString(),
        p: j['p'].toString(),
        m: j['m']?.toString(),
        t: (j['t'] ?? '').toString(),
        l: (j['l'] is num && (j['l'] as num) != 0) ? (j['l'] as num).toDouble() : null, // 0.0 は測定失敗の印
        f: (j['f'] is String && (j['f'] as String).isNotEmpty) ? j['f'] as String : null,
      );

  Map<String, dynamic> toJson() =>
      {'u': u, 'p': p, 'm': m, 't': t, if (l != null) 'l': l, if (f != null) 'f': f};
}

class PList {
  String id;
  String name;
  List<Item> items;
  bool offline;
  PList({
    required this.id,
    required this.name,
    required this.items,
    this.offline = false,
  });
}

class AppState {
  List<PList> pls;
  String? cur;
  bool shuffle;
  bool norm;
  bool viz; // スペアナ・鍵盤の表示 (OFFなら描画も解析データの取得もしない。電池節約)
  String dir;
  Set<String> kinds = {}; // 全リストで再生する曲の種類（空なら全部）

  AppState({
    List<PList>? pls,
    this.cur,
    this.shuffle = false,
    this.norm = true,
    this.viz = false,
    this.dir = '',
  }) : pls = pls ?? [];

  factory AppState.fromJson(Map<String, dynamic> j) {
    final s = AppState();
    final pls = j['pls'];
    if (pls is List) {
      for (final p in pls) {
        if (p is! Map) continue;
        final items = <Item>[];
        final its = p['items'];
        if (its is List) {
          for (final x in its) {
            if (x is Map && x['p'] != null) {
              items.add(Item.fromJson(x.cast<String, dynamic>()));
            }
          }
        }
        s.pls.add(PList(
          id: (p['id'] ?? _uid()).toString(),
          name: (p['name'] ?? 'リスト').toString(),
          items: items,
          offline: p['off'] == true,
        ));
      }
    }
    s.cur = j['cur']?.toString();
    s.shuffle = j['shuffle'] == true;
    s.norm = j['norm'] != false;
    s.viz = j['viz'] == true;
    s.dir = (j['dir'] ?? '').toString();
    if (j['kinds'] is List) s.kinds = {for (final k in j['kinds'] as List) k.toString()};
    return s;
  }

  Map<String, dynamic> toJson() => {
        'v': 1,
        'pls': [
          for (final p in pls)
            {
              'id': p.id,
              'name': p.name,
              'off': p.offline,
              'items': [for (final i in p.items) i.toJson()],
            }
        ],
        'cur': cur,
        'shuffle': shuffle,
        'norm': norm,
        'viz': viz,
        'dir': dir,
        'kinds': kinds.toList(),
      };
}

// ------------------------------------------------------------ サーバーAPI
class ApiError implements Exception {
  final String msg;
  ApiError(this.msg);
  @override
  String toString() => msg;
}

class Api {
  String base;
  final http.Client c = GateClient();
  Api(this.base);

  Uri _u(String path, [Map<String, String>? q]) {
    final b = Uri.parse(base);
    return b.replace(path: '/music/api/$path', queryParameters: q);
  }

  Future<dynamic> _get(Uri u, {int sec = 30}) async {
    final r = await c.get(u).timeout(Duration(seconds: sec));
    dynamic body;
    try {
      body = jsonDecode(utf8.decode(r.bodyBytes));
    } catch (_) {
      body = null;
    }
    if (r.statusCode != 200) {
      throw ApiError(body is Map && body['error'] != null
          ? body['error'].toString()
          : 'HTTP ${r.statusCode}');
    }
    return body;
  }

  Future<Map<String, dynamic>?> loadState() async {
    final j = await _get(_u('state'));
    if (j is Map) return j.cast<String, dynamic>();
    return null;
  }

  Future<void> saveState(Map<String, dynamic> s) async {
    final r = await c
        .post(_u('state'),
            headers: {'Content-Type': 'application/json'}, body: jsonEncode(s))
        .timeout(const Duration(seconds: 20));
    if (r.statusCode != 200) throw ApiError('HTTP ${r.statusCode}');
  }

  Future<Map<String, dynamic>> ls(String d) async {
    final j = await _get(_u('ls', {'d': d}));
    return (j as Map).cast<String, dynamic>();
  }

  Future<List<Item>> tracks(String p) async {
    final j = await _get(_u('tracks', {'p': p}), sec: 300);
    final l = (j as Map)['items'] as List;
    return [
      for (final e in l) Item.fromJson((e as Map).cast<String, dynamic>())
    ];
  }

  Map<String, String> _q(Item it) {
    final m = it.m;
    return {'p': it.p, if (m != null && m.isNotEmpty) 'm': m};
  }

  Uri fileUri(Item it) => _u('file', _q(it));
  // 端末に保存する用 (FLAC/WAV はサーバーでAAC 192kに圧縮されて届く)
  Uri dlUri(Item it) => _u('file_dl', _q(it));

  // 音量情報 {lufs, gain, ref}。plId を渡すと「そのリストで一番小さい曲」に揃えた補正値になる
  Future<Map?> gainInfo(Item it, [String? plId, int sec = 40, double? lufs]) async {
    try {
      final q = _q(it);
      if (plId != null) q['pl'] = plId;
      if (lufs != null) q['l'] = lufs.toString();
      final j = await _get(_u('gain', q), sec: sec);
      return j is Map ? j : null;
    } catch (_) {
      return null;
    }
  }

  Future<double> gain(Item it, [String? plId]) async {
    final j = await gainInfo(it, plId);
    final g = j == null ? null : j['gain'];
    return g is num ? g.toDouble() : 0.0;
  }

  // スマホ内の曲をサーバーに一度だけ送って、音量(LUFS)を測ってもらう (サーバーには残らない)
  Future<double?> uploadLufs(File f, String ext) async {
    try {
      final len = await f.length();
      if (len > 150 * 1024 * 1024) return null;
      final req = http.StreamedRequest('POST', _u('lufs_upload', {'x': ext}));
      req.contentLength = len;
      req.headers['Content-Type'] = 'application/octet-stream';
      f.openRead().listen(req.sink.add,
          onDone: req.sink.close, onError: (_) => req.sink.close());
      final res = await c.send(req).timeout(const Duration(minutes: 5));
      final body = await res.stream.bytesToString();
      if (res.statusCode != 200) return null;
      final j = jsonDecode(body);
      final l = j is Map ? j['lufs'] : null;
      return (l is num && l != 0) ? l.toDouble() : null;
    } catch (_) {
      return null;
    }
  }

  // スマホ内の WAV/FLAC をサーバーに送って AAC に圧縮してもらい、dst に保存する (サーバーには残らない)
  Future<bool> compressUpload(File src, File dst, String ext) async {
    final tmp = File('${dst.path}.part');
    try {
      final len = await src.length();
      if (len > 150 * 1024 * 1024) return false;
      final req = http.StreamedRequest('POST', _u('compress_upload', {'x': ext}));
      req.contentLength = len;
      req.headers['Content-Type'] = 'application/octet-stream';
      src.openRead().listen(req.sink.add,
          onDone: req.sink.close, onError: (_) => req.sink.close());
      final res = await c.send(req).timeout(const Duration(minutes: 15));
      if (res.statusCode != 200) {
        await res.stream.drain<void>();
        return false;
      }
      final sink = tmp.openWrite();
      try {
        await sink.addStream(res.stream.timeout(const Duration(minutes: 2)));
      } finally {
        await sink.close();
      }
      if (await tmp.length() < 1024) {
        await tmp.delete();
        return false;
      }
      await tmp.rename(dst.path);
      return true;
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      return false;
    }
  }

  // リスト内の未測定の曲を、サーバーが裏で測っておく
  /// サーバーにある SoundFont（HiDef など、スマホに入れるには大きいもの）
  Future<List<String>> sfList() async {
    try {
      final j = await _get(_u('sf_list'), sec: 8);
      return [for (final n in (j['sf'] as List? ?? const [])) n.toString()];
    } catch (_) {
      return const [];
    }
  }

  /// 事前変換ストック（サーバーの hot_music に入れて変換された曲）の一覧
  Future<Map<String, dynamic>> stockList() async {
    final j = await _get(_u('stock_list'), sec: 15);
    return (j as Map).cast<String, dynamic>();
  }

  Future<bool> downloadStock(String n, File dst) async {
    final tmp = File('${dst.path}.part');
    try {
      final res = await c
          .send(http.Request('GET', _u('stock_file', {'n': n})))
          .timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) {
        await res.stream.drain<void>();
        return false;
      }
      final sink = tmp.openWrite();
      try {
        await sink.addStream(res.stream.timeout(const Duration(minutes: 2)));
      } finally {
        await sink.close();
      }
      if (await tmp.length() < 1024) {
        await tmp.delete();
        return false;
      }
      await tmp.rename(dst.path);
      return true;
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      return false;
    }
  }

  Future<void> measureList(String plId) async {
    try {
      await _get(_u('measure', {'pl': plId}), sec: 10);
    } catch (_) {}
  }

  // 圧縮ファイル内の曲を先に展開させる (次の曲の先読み)
  void warm(Item it) {
    c.get(fileUri(it), headers: {'Range': 'bytes=0-0'}).then((_) {}, onError: (_) {});
  }
}

// ------------------------------------------------------------ スマホへの保存
// 「保存ON」のリストの曲を端末に保存し、リストの増減に合わせてファイルも増減する。
class Offline {
  Offline(this.h);
  final MusicHandler h;
  Directory? dir;
  Directory? phoneDir; // スマホ内のファイルを取り込む場所
  Map<String, dynamic> idx = {}; // key -> {f: ファイル名, l: 音量LUFS, n: サイズ}
  String status = '';
  bool _syncing = false;
  bool _again = false;
  bool _force = false;
  bool get forced => _force;

  Future<void> init() async {
    try {
      final base = await getApplicationDocumentsDirectory();
      final d = Directory('${base.path}/music_offline');
      if (!await d.exists()) await d.create(recursive: true);
      dir = d;
      final pd = Directory('${base.path}/music_local');
      if (!await pd.exists()) await pd.create(recursive: true);
      phoneDir = pd;
      final f = File('${d.path}/index.json');
      if (await f.exists()) {
        idx = (jsonDecode(await f.readAsString()) as Map).cast<String, dynamic>();
      }
    } catch (_) {
      dir = null;
    }
    try {
      Connectivity().onConnectivityChanged.listen((r) {
        if (_isWifi(r)) requestSync();
        if (!r.contains(ConnectivityResult.none)) unawaited(h.pushPending());
      });
    } catch (_) {}
  }

  bool _isWifi(List<ConnectivityResult> r) =>
      r.contains(ConnectivityResult.wifi) || r.contains(ConnectivityResult.ethernet);

  Future<bool> _wifi() async {
    try {
      return _isWifi(await Connectivity().checkConnectivity());
    } catch (_) {
      return false;
    }
  }

  Future<String> netInfo() async {
    try {
      final r = await Connectivity().checkConnectivity();
      return r.map((e) => e.name).join(',');
    } catch (_) {
      return '不明';
    }
  }

  bool has(Item it) => it.isPhone
      ? (localPath(it) != null || Pmd.hasSrc(phoneDir, it.p.substring(6)))
      : idx.containsKey(it.key);

  String? localPath(Item it) {
    if (it.isPhone) {
      final pd = phoneDir;
      if (pd == null) return null;
      final pp = '${pd.path}/${it.p.substring(6)}';
      return File(pp).existsSync() ? pp : null;
    }
    final d = dir;
    final e = idx[it.key];
    if (d == null || e == null) return null;
    final p = '${d.path}/${e['f']}';
    return File(p).existsSync() ? p : null;
  }

  double? localLufs(Item it) {
    final e = idx[it.key];
    final l = e == null ? null : e['l'];
    return (l is num && l != 0) ? l.toDouble() : null; // 0.0 は測定失敗の印
  }

  int get bytes {
    var n = 0;
    for (final v in idx.values) {
      final x = v['n'];
      if (x is num) n += x.toInt();
    }
    return n;
  }

  String get summary =>
      '保存: ${idx.length}曲 / ${(bytes / 1048576).toStringAsFixed(0)}MB';

  // 端末内の使用量の内訳 (設定画面に出す。どこが大きいか調べる用)
  Future<String> usage() async {
    Future<int> sz(Directory d, {String? skip}) async {
      var n = 0;
      try {
        if (!await d.exists()) return 0;
        await for (final e in d.list(recursive: true, followLinks: false)) {
          if (e is! File) continue;
          if (skip != null && e.path.contains('/$skip/')) continue;
          n += await e.length();
        }
      } catch (_) {}
      return n;
    }

    String mb(int n) => '${(n / 1048576).toStringAsFixed(0)}MB';
    try {
      final base = await getApplicationDocumentsDirectory();
      final srv = await sz(Directory('${base.path}/music_offline'));
      final loc = await sz(Directory('${base.path}/music_local'), skip: 'pmdsrc');
      final src = await sz(Directory('${base.path}/music_local/pmdsrc'));
      final viz = await sz(Directory('${base.path}/music_viz'));
      final lib = await sz(Directory('${base.path}/pmdlib'));
      var tmp = 0;
      try {
        tmp = await sz(await getTemporaryDirectory());
      } catch (_) {}
      return '内訳: サーバー曲 ${mb(srv)} / スマホ曲(WAV含む) ${mb(loc)} / PMD本体 ${mb(src)} / 解析 ${mb(viz)} / 音色 ${mb(lib)} / キャッシュ ${mb(tmp)}';
    } catch (_) {
      return '';
    }
  }

  Future<void> _saveIdx() async {
    final d = dir;
    if (d == null) return;
    try {
      await File('${d.path}/index.json').writeAsString(jsonEncode(idx));
    } catch (_) {}
  }

  // スマホ内の曲のうち音量が未測定のものを、サーバーに送って測ってもらう (Wi-Fi のとき)
  Future<void> _measurePhone() async {
    final todo = <Item>[];
    for (final pl in h.S.pls) {
      for (final it in pl.items) {
        if (it.isPhone && it.l == null) todo.add(it);
      }
    }
    if (todo.isEmpty) return;
    if (!_force && !await _wifi()) return;
    final seen = <String, double>{};
    var changed = false;
    for (final it in todo) {
      var l = seen[it.p];
      if (l == null) {
        final fn0 = it.p.substring(6);
        final had = localPath(it) != null;
        final path = had ? localPath(it) : await Pmd.ensureWav(phoneDir, fn0);
        if (path == null) continue;
        status = 'スマホ内の曲の音量を測定中';
        h.notifyUi();
        // WAV(PMD由来など)は端末内で測る (送らないので速く、オフラインでも可)。測れなければサーバーに送る
        l = await Lufs.ofWav(path) ?? await h.api.uploadLufs(File(path), path.split('.').last);
        if (!had && h.nowItem?.p != it.p) await Pmd.dropWav(phoneDir, fn0);
        if (l == null) break;
        seen[it.p] = l;
      }
      it.l = l;
      changed = true;
    }
    if (changed) h.saveSoon();
  }

  // 大きいスマホ内の WAV/FLAC を、サーバーで AAC 192k に圧縮して置き換える (Wi-Fi のとき)
  // PMD の曲も、一度だけWAVを作って AAC にして残す (再生のたびに音を作り直さない。電池節約)
  Future<void> _compressPhone() async {
    final pd = phoneDir;
    if (pd == null || !h.stateReady) return;
    if (!_force && !await _wifi()) return;
    final todo = <String>[];
    for (final pl in h.S.pls) {
      for (final it in pl.items) {
        if (!it.isPhone) continue;
        final fn = it.p.substring(6);
        final low = fn.toLowerCase();
        if (!(low.endsWith('.wav') || low.endsWith('.flac'))) continue;
        if (todo.contains(fn)) continue;
        if (Pmd.hasSrc(pd, fn)) {
          if (Pmd.isGameSrc(pd, fn)) continue; // .dew/.bfm/.agb/.nsf/.spc は元データのまま鳴らす（AACにしない）
          if (low.endsWith('.wav')) todo.add(fn); // WAVが無くても、PMD本体から作る
          continue;
        }
        final f = File('${pd.path}/$fn');
        try {
          if (!f.existsSync() || f.lengthSync() < 8 * 1024 * 1024) continue;
        } catch (_) {
          continue;
        }
        todo.add(fn);
      }
    }
    if (todo.isEmpty) return;
    var done = 0;
    var fail = 0;
    for (final fn in todo) {
      if (!_force && !await _wifi()) break;
      if (h.nowItem?.p == 'local:$fn') continue; // 再生中のファイルは、次の機会に
      status = 'スマホ内の曲を圧縮中 ${done + 1}/${todo.length}';
      h.notifyUi();
      final dot = fn.lastIndexOf('.');
      final stem = fn.substring(0, dot);
      final dst = File('${pd.path}/$stem.m4a');
      if (Pmd.hasSrc(pd, fn)) {
        final made = await Pmd.ensureWav(pd, fn);
        if (made == null) continue; // PMDの音を作れなかった
        if (made.toLowerCase().endsWith('.m4a')) {
          done++; // MIDIをサーバーで音にして、もう AAC になっている
          continue;
        }
      }
      final ok = await h.api.compressUpload(
          File('${pd.path}/$fn'), dst, fn.substring(dot + 1).toLowerCase());
      if (!ok) {
        if (++fail >= 3) break; // サーバーが落ちているときは、続けない
        continue;
      }
      h.replacePhoneFile('local:$fn', 'local:$stem.m4a');
      try {
        await File('${pd.path}/$fn').delete();
      } catch (_) {}
      done++;
    }
    h.notifyUi();
  }

  // どのリストにも無くなったスマホ内ファイルの取り込みコピーを消す
  Future<void> gcPhone() async {
    final pd = phoneDir;
    if (pd == null || !h.stateReady) return;
    try {
      final used = <String>{};
      for (final pl in h.S.pls) {
        for (final it in pl.items) {
          if (it.isPhone) used.add(it.p.substring(6));
        }
      }
      await for (final e in pd.list()) {
        if (e is File && !used.contains(e.uri.pathSegments.last)) {
          try {
            // 圧縮の置き換え直後のファイルを巻き込まないよう、できたばかりのものは残す
            if (DateTime.now().difference(e.lastModifiedSync()).inMinutes < 3) continue;
            await e.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  Future<void> requestSync({bool force = false}) async {
    if (dir == null) return;
    unawaited(_prepareNsf());
    if (force) _force = true;
    if (_syncing) {
      _again = true;
      return;
    }
    _syncing = true;
    try {
      do {
        _again = false;
        await _run();
      } while (_again);
    } catch (_) {
    } finally {
      _syncing = false;
      _force = false;
      h.notifyUi();
    }
  }

  bool _preparing = false;

  // ファミコンの曲の長さを、裏で先に調べておく (通信は使わない)
  Future<void> _prepareNsf() async {
    final pd = phoneDir;
    if (_preparing || pd == null || !h.stateReady) return;
    _preparing = true;
    try {
      final files = <String>{
        for (final pl in h.S.pls)
          for (final it in pl.items)
            if (it.isPhone) it.p.substring(6)
      };
      for (final fn in files) {
        await Pmd.prepareNsf(pd, fn);
      }
    } catch (_) {
    } finally {
      _preparing = false;
    }
  }

  Future<void> _run() async {
    final d = dir!;
    if (!h.stateReady) return; // リストを読み込む前は、何も消さない・何も落とさない
    final want = <String, Item>{};
    for (final pl in h.S.pls) {
      if (!pl.offline) continue;
      for (final it in pl.items) {
        if (it.isPhone) continue;
        want.putIfAbsent(it.key, () => it);
      }
    }
    // 1) リストから無くなった曲・消えたファイルを整理
    var changed = false;
    for (final k in idx.keys.toList()) {
      final f = idx[k]['f'].toString();
      final missing = !File('${d.path}/$f').existsSync();
      if (!want.containsKey(k) || missing) {
        try {
          if (!missing) await File('${d.path}/$f').delete();
        } catch (_) {}
        idx.remove(k);
        changed = true;
      }
    }
    try {
      final known = <String>{'index.json'};
      for (final v in idx.values) {
        known.add(v['f'].toString());
      }
      await for (final e in d.list()) {
        if (e is! File) continue;
        final n = e.uri.pathSegments.last;
        if (!known.contains(n)) {
          try {
            await e.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
    if (changed) await _saveIdx();

    // 音量(LUFS)が未記録の保存済み曲は、つながるときに補っておく (オフラインでも揃えられるように)
    for (final k in idx.keys.toList()) {
      final it = want[k];
      if (it == null || (idx[k]['l'] != null && idx[k]['l'] != 0)) continue;
      final j = await h.api.gainInfo(it, null, 15);
      final l = j == null ? null : j['lufs'];
      if (l is! num) break;
      idx[k]['l'] = l.toDouble();
      await _saveIdx();
    }

    await _compressPhone();
    await _measurePhone();
    if (_force || await _wifi()) {
      // 全リストの音量測定をサーバーに頼む (基準になる一番静かな曲を、先に確定させる)
      if (h.S.norm) {
        for (final pl in h.S.pls.toList()) {
          await h.api.measureList(pl.id);
        }
      }
      if (h.S.viz) await VizStore.prefetchAll(h);
    }

    // 2) 足りない曲をダウンロード (Wi-Fi のときだけ。「今すぐ保存」は回線を問わない)
    // 無圧縮・可逆圧縮(FLAC/WAV)のまま保存してある曲は、圧縮版に入れ替える (古いファイルは後で自動で消える)
    bool big(String k) {
      final f = (idx[k]['f'] ?? '').toString().toLowerCase();
      return f.endsWith('.flac') || f.endsWith('.wav');
    }

    final todo = want.entries.where((e) => !idx.containsKey(e.key) || big(e.key)).toList();
    final total = want.length;
    var done = total - todo.length;
    if (todo.isEmpty) {
      status = total == 0 ? '' : '保存済み $total曲';
      h.notifyUi();
      return;
    }
    var failed = 0;
    for (final e in todo) {
      if (!_force && !await _wifi()) {
        status = 'Wi-Fi待ち $done/$total曲';
        h.notifyUi();
        return;
      }
      status = '保存中 ${done + 1}/$total曲';
      h.notifyUi();
      if (await _download(e.key, e.value)) {
        done++;
      } else {
        failed++;
      }
      if (_again) return;
    }
    status = failed == 0 ? '保存済み $done/$total曲' : '保存済み $done/$total曲（失敗$failed）';
    h.notifyUi();
  }

  String _extOf(String? ct) {
    final c = (ct ?? '').toLowerCase();
    if (c.contains('mpeg')) return 'mp3';
    if (c.contains('mp4')) return 'm4a';
    if (c.contains('aac')) return 'aac';
    if (c.contains('flac')) return 'flac';
    if (c.contains('ogg')) return 'ogg';
    if (c.contains('wav')) return 'wav';
    return 'bin';
  }

  Future<bool> _download(String key, Item it) async {
    final d = dir!;
    final tmp = File('${d.path}/$key.part');
    try {
      final req = http.Request('GET', h.api.dlUri(it));
      // 圧縮に時間がかかる曲があるので、最初の返事は長めに待つ
      final res = await h.api.c.send(req).timeout(const Duration(minutes: 10));
      if (res.statusCode != 200) {
        await res.stream.drain<void>();
        return false;
      }
      final name = '$key.${_extOf(res.headers['content-type'])}';
      final sink = tmp.openWrite();
      try {
        await sink.addStream(res.stream.timeout(const Duration(seconds: 60)));
      } finally {
        await sink.close();
      }
      await tmp.rename('${d.path}/$name');
      final j = await h.api.gainInfo(it, null, 30);
      final l = j == null ? null : j['lufs'];
      final n = await File('${d.path}/$name').length();
      final old = idx[key] == null ? null : idx[key]['f']?.toString();
      idx[key] = {'f': name, 'l': l is num ? l.toDouble() : null, 'n': n};
      if (old != null && old != name) {
        try {
          await File('${d.path}/$old').delete(); // 入れ替え前の大きいファイルを消す
        } catch (_) {}
      }
      await _saveIdx();
      return true;
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      return false;
    }
  }
}

// ------------------------------------------------------------ プレーヤー本体
late MusicHandler handler;
String? svcError; // 通知サービスの初期化エラー (診断用)

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    handler = await AudioService.init(
      builder: () => MusicHandler(),
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'com.chako.music_app.playback',
        androidNotificationChannelName: 'MUSIC再生',
      ),
    );
  } catch (e) {
    svcError = '$e';
    handler = MusicHandler();
  }
  runApp(const MusicApp());
}

class MusicHandler extends BaseAudioHandler with SeekHandler {
  // 他アプリ(ゲーム等)に音声フォーカスを奪われても止めない。着信など一時的な割り込みだけ止める
  final AudioPlayer player = AudioPlayer(handleInterruptions: false);
  bool _pausedByCall = false;
  bool _ducked = false; // ナビの案内中で音量を下げている
  int _intr = 0;
  final ValueNotifier<int> rev = ValueNotifier<int>(0);
  Api api = Api(kDefaultBase);
  AppState S = AppState();
  late final Offline off = Offline(this);

  String? playPl;
  String? playU;
  List<String> order = [];
  double gainDb = 0;
  bool loading = true;
  // リスト情報を読み込めた後だけ true。読み込み前に保存の同期が走って、保存済みの曲を消さないための印
  bool stateReady = false;
  String? error;

  int _seq = 0;
  int _err = 0;
  int _errSeq = -1;
  int _endSeq = -1;
  // 読み込みが終わった曲の番号。切り替え中に前の曲が終わっても、次へ飛ばさないための印
  int _loadedSeq = -1;
  Timer? _saveT;
  bool _inited = false;

  MusicHandler() {
    _ensureDefault();
    _initSession();
    player.playbackEventStream.listen((_) => _pushState(),
        onError: (Object e, StackTrace st) {
      _onError();
    });
    player.processingStateStream.listen((s) {
      if (s == ProcessingState.completed &&
          playU != null &&
          _loadedSeq == _seq &&
          _endSeq != _seq) {
        _endSeq = _seq;
        _step(1);
      }
      _notify();
    });
    player.playerStateStream.listen((s) {
      if (s.playing && s.processingState == ProcessingState.ready) _err = 0;
      _pushState();
      _notify();
    });
  }

  Future<void> _initSession() async {
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());
      session.interruptionEventStream.listen((e) async {
        // duck/unknown(ゲームの恒久フォーカス)は無視。pause = 着信やナビの案内など一時的な割り込み
        if (e.begin) {
          if (e.type != AudioInterruptionType.pause) return;
          final n = ++_intr;
          // 着信・通話は一時停止、それ以外(ナビの案内など)は音量を下げて鳴らし続ける。
          // 着信は通話の状態になるのが少し遅れることがあるので、何度か確かめる
          for (final wait in const [0, 700, 1500]) {
            await Future.delayed(Duration(milliseconds: wait));
            if (n != _intr) return;
            if (await _inCall()) {
              if (n != _intr) return;
              if (player.playing) {
                _pausedByCall = true;
                await player.pause();
              }
              return;
            }
            if (n != _intr) return;
            if (!_ducked) {
              _ducked = true;
              await _setGain(gainDb);
            }
          }
        } else {
          _intr++;
          if (_ducked) {
            _ducked = false;
            await _setGain(gainDb);
          }
          if (_pausedByCall) {
            _pausedByCall = false;
            player.play();
          }
        }
      });
    } catch (_) {}
  }

  Future<bool> _inCall() async {
    try {
      final m = await AndroidAudioManager().getMode();
      return m == AndroidAudioHardwareMode.ringtone ||
          m == AndroidAudioHardwareMode.inCall ||
          m == AndroidAudioHardwareMode.inCommunication;
    } catch (_) {
      return true; // 分からないときは止める
    }
  }

  void _notify() => rev.value++;
  void notifyUi() => _notify();

  void _pushState() {
    try {
      final ps = player.processingState;
      final loading =
          ps == ProcessingState.loading || ps == ProcessingState.buffering;
      playbackState.add(PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          if (player.playing) MediaControl.pause else MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const {MediaAction.seek},
        androidCompactActionIndices: const [0, 1, 2],
        processingState: ps == ProcessingState.idle
            ? AudioProcessingState.idle
            : (loading ? AudioProcessingState.buffering : AudioProcessingState.ready),
        playing: player.playing,
        updatePosition: player.position,
        bufferedPosition: player.bufferedPosition,
        speed: player.speed,
      ));
    } catch (_) {}
  }

  // ---------------- 状態
  void _ensureDefault() {
    if (S.pls.isEmpty) {
      S.pls.add(PList(id: _uid(), name: 'リスト1', items: []));
    }
    if (_pl(S.cur) == null) S.cur = S.pls.first.id;
  }

  PList? _allCache;
  String _allSig = '';

  /// 全リスト再生モード。ONの間は、どのリストの曲を選んでも全リストの中で続ける
  bool allMode = false;

  /// 同じ曲（別リストのコピー含む）が、全リストの中でどの曲かを探す
  String? _allUOf(Item it) {
    final k = it.dupKeys.first;
    for (final x in _allList().items) {
      if (x.dupKeys.first == k) return x.u;
    }
    return null;
  }

  /// 一覧から曲を選んだとき。全リスト再生モードなら全リストの中で再生する
  Future<void> playFromList(String plId, String u) async {
    if (plId == kAllId) allMode = true;
    if (allMode && plId != kAllId) {
      final pl = _pl(plId);
      final i = pl == null ? -1 : pl.items.indexWhere((x) => x.u == u);
      if (i >= 0) {
        final vu = _allUOf(pl!.items[i]);
        if (vu != null && _allView().items.any((x) => x.u == vu)) {
          await playItem(kAllId, vu);
          return;
        }
      }
    }
    await playItem(plId, u);
  }

  void toggleAll() {
    allMode = !allMode;
    final it = nowItem;
    if (it != null) {
      if (allMode && playPl != kAllId) {
        // 今の曲はそのまま、次から全リストの中で続ける
        final vu = _allUOf(it);
        if (vu != null) {
          playPl = kAllId;
          playU = vu;
          order = _buildOrder(_allView(), vu);
        }
      } else if (!allMode && playPl == kAllId) {
        // 今の曲が入っているリストに戻る
        final k = it.dupKeys.first;
        outer:
        for (final p in S.pls) {
          for (final y in p.items) {
            if (y.dupKeys.first == k) {
              playPl = p.id;
              playU = y.u;
              order = _buildOrder(p, y.u);
              break outer;
            }
          }
        }
      }
      _pushState();
    }
    _notify();
    toast(allMode ? '全リスト再生 ON（どのリストの曲も混ぜて続けます）' : '全リスト再生 OFF');
  }

  /// 全リストの曲をまとめた仮のリスト。同じ曲は1回だけ。リストが変わったら作り直す
  PList _allList() {
    final sig = S.pls
        .map((p) => '${p.id}:${p.items.length}:${p.items.isEmpty ? '' : p.items.last.u}')
        .join(',');
    final c = _allCache;
    if (c != null && sig == _allSig) return c;
    final seen = <String>{};
    final items = <Item>[];
    for (final p in S.pls) {
      for (final it in p.items) {
        if (seen.add(it.dupKeys.first)) items.add(it);
      }
    }
    _allSig = sig;
    return _allCache = PList(id: kAllId, name: '全リスト', items: items);
  }

  final Map<String, String> _kindCache = {};

  String kindOf(Item it) {
    final pd = off.phoneDir;
    final k = pd == null ? Pmd.kindOf(null, it.p) : _kindCache[it.p] ??= Pmd.kindOf(pd, it.p);
    return k == 'audio' ? _oldKind(it) : k;
  }

  // 古い版で音声に変換して追加した曲は、元データ(.m/.mid)も目印(f)も残っていないので、曲名で分ける
  static final RegExp _oldPmd = RegExp(r'^\d{3} ');
  static final RegExp _oldMidi = RegExp(r'^(ssg|kog|th\d+)_\d+$');

  String _oldKind(Item it) {
    if (!it.isPhone || it.f != null) return 'audio';
    final p = it.p.toLowerCase();
    if (!p.endsWith('.wav') && !p.endsWith('.m4a')) return 'audio';
    if (_oldPmd.hasMatch(it.t)) return 'pmd';
    if (_oldMidi.hasMatch(it.t)) return 'midi';
    return 'audio';
  }

  /// 全リストにある種類ごとの曲数
  Map<String, int> kindCounts() {
    final n = <String, int>{};
    for (final it in _allList().items) {
      final k = kindOf(it);
      n[k] = (n[k] ?? 0) + 1;
    }
    return n;
  }

  /// 選んでいる種類（もう曲が無い種類は数えない）
  Set<String> get activeKinds =>
      S.kinds.isEmpty ? <String>{} : S.kinds.intersection(kindCounts().keys.toSet());

  /// 全リストのうち、選んでいる種類の曲だけ。表示と再生はこれを使う
  PList _allView() {
    final all = _allList();
    final ks = activeKinds;
    if (ks.isEmpty) return all;
    return PList(id: kAllId, name: '全リスト', items: [
      for (final it in all.items)
        if (ks.contains(kindOf(it))) it
    ]);
  }

  /// 種類を選ぶ／外す。null は「全部」
  void toggleKind(String? k) {
    if (k == null) {
      S.kinds = {};
    } else {
      final ks = activeKinds;
      if (!ks.remove(k)) ks.add(k);
      S.kinds = ks;
    }
    if (playPl == kAllId) order = _buildOrder(_allView(), playU);
    _save();
    _notify();
  }

  /// 全リストをシャッフルして再生する
  Future<void> playAllShuffle() async {
    final pl = _allView();
    if (pl.items.isEmpty) {
      toast('曲がありません');
      return;
    }
    if (!S.shuffle) {
      S.shuffle = true;
      _save();
    }
    allMode = true;
    final u = pl.items[_rnd.nextInt(pl.items.length)].u;
    final names = activeKinds.map((k) => kKindNames[k]).join('・');
    toast('全リスト${names.isEmpty ? '' : ' [$names]'}（${pl.items.length}曲）をシャッフル再生');
    await playItem(kAllId, u);
  }

  PList? _pl(String? id) {
    if (id == kAllId) return _allView();
    for (final p in S.pls) {
      if (p.id == id) return p;
    }
    return null;
  }

  PList get curPl => _pl(S.cur) ?? S.pls.first;

  Item? get nowItem {
    final pl = playPl == kAllId ? _allList() : _pl(playPl);
    final u = playU;
    if (pl == null || u == null) return null;
    for (final i in pl.items) {
      if (i.u == u) return i;
    }
    return null;
  }

  bool get isPlaying => player.playing && playU != null;

  String get subText {
    final it = nowItem;
    final pl = _pl(playPl);
    if (it == null || pl == null) return '';
    final n = pl.items.indexWhere((x) => x.u == it.u) + 1;
    var s = '${pl.name}  $n/${pl.items.length}';
    if (S.norm && gainDb < 0) s += '  補正 ${gainDb.toStringAsFixed(1)}dB';
    return s;
  }

  Future<void> init() async {
    if (_inited) return;
    _inited = true;
    final prefs = await SharedPreferences.getInstance();
    api = Api(prefs.getString('base') ?? kDefaultBase);
    Pmd.serverBase = api.base;
    Pmd.onRenamed = (o, n) => replacePhoneFile('local:$o', 'local:$n');
    await Net.init();
    Net.forced = () => off.forced;
    await off.init();
    try {
      if (await Permission.notification.isDenied) {
        await Permission.notification.request();
      }
    } catch (_) {}
    await reload();
    await resetNsfRenders(prefs);
    _initOpenWith();
    unawaited(cleanCache());
  }

  /// キャッシュの掃除。ファイル選択（file_picker）や「開く」で受け取ったときのコピーは
  /// アプリ内に取り込み済みなので、残しておく必要がない
  Future<void> cleanCache() async {
    try {
      await FilePicker.platform.clearTemporaryFiles();
    } catch (_) {}
    try {
      final t = await getTemporaryDirectory();
      final old = DateTime.now().subtract(const Duration(minutes: 10));
      for (final name in const ['file_picker', 'opened']) {
        final d = Directory('${t.path}/$name');
        if (!await d.exists()) continue;
        await for (final e in d.list(recursive: true, followLinks: false)) {
          if (e is! File) continue;
          try {
            if ((await e.lastModified()).isBefore(old)) await e.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  // ---- ほかのアプリ（ファイルマネージャなど）から「開く」で渡された曲 ----
  static const _openCh = MethodChannel('music_app/open');

  void _initOpenWith() {
    _openCh.setMethodCallHandler((call) async {
      if (call.method == 'opened') await _takeOpened();
      return null;
    });
    unawaited(_takeOpened());
  }

  Future<void> _takeOpened() async {
    try {
      final r = await _openCh.invokeMethod<Map>('take');
      if (r == null) return;
      final path = r['path'] as String?;
      final name = (r['name'] as String?) ?? 'song.mid';
      if (path == null) return;
      final size = await File(path).length();
      final it = await addOneFile(path, name, size);
      unawaited(cleanCache());
      if (it == null) {
        toast('この曲は開けませんでした');
        return;
      }
      final pl = curPl;
      if (pl.id == kAllId) {
        toast('全リストには追加できません。追加するリストを選んでください');
        return;
      }
      final same = findDup(it);
      if (same != null) {
        // もうリストにある曲なら、追加せずにそれを再生する
        toast('同じ曲がリストにあるので、それを再生します');
        await playItem(pl.id, same.u);
        return;
      }
      addItems([it]);
      if (pl.items.isNotEmpty) await playItem(pl.id, pl.items.last.u);
    } catch (_) {}
  }

  static const _audioExts = {
    'mp3', 'm4a', 'aac', 'flac', 'wav', 'ogg', 'oga', 'opus', 'wma', 'mp4', '3gp', 'amr', 'mka', 'webm'
  };

  /// 1曲をアプリ内に取り込んで Item にする。MIDI/.MUS は SoundFont で鳴らす形で保存する。
  /// 取り込めないものは null。
  Future<Item?> addOneFile(String src, String name, int size) async {
    final pd = off.phoneDir;
    if (pd == null) return null;
    final dot = name.lastIndexOf('.');
    final ext = dot > 0 ? name.substring(dot + 1).toLowerCase() : '';
    final fid = '${name.split('/').last.toLowerCase()}|$size';
    if (ext == 'mid' || ext == 'midi' || ext == 'mus') {
      final stem = _hash('pmd|$name|$size');
      final it = Item(u: _uid(), p: 'local:$stem.wav', m: null, t: _stem(name), f: fid);
      if (findDup(it) != null) return it; // もうリストにある曲はコピーしない（addItems で弾かれる）
      if (!await Pmd.probe(src)) return null;
      await Pmd.addSource(pd, src, stem);
      return it;
    }
    if (!_audioExts.contains(ext)) return null;
    final fn = '${_hash('$name|$size')}.$ext';
    final it = Item(u: _uid(), p: 'local:$fn', m: null, t: _stem(name), f: fid);
    if (findDup(it) != null) return it;
    final dst = File('${pd.path}/$fn');
    if (!await dst.exists()) await File(src).copy(dst.path);
    return it;
  }

  /// ストックの曲をスマホにコピーして、いまのリストに追加する（音量は変換時に測定済み）
  Future<void> addStock(List<Map<String, dynamic>> sel) async {
    final pd = off.phoneDir;
    if (pd == null) {
      toast('保存場所を用意できません');
      return;
    }
    final items = <Item>[];
    var fail = 0;
    for (final e in sel) {
      final n = e['n'].toString();
      final dot = n.lastIndexOf('.');
      final fn = '${_hash('stock|$n')}${dot > 0 ? n.substring(dot) : ''}';
      final lu = e['l'];
      final it = Item(
          u: _uid(),
          p: 'local:$fn',
          m: null,
          t: e['t'].toString(),
          l: (lu is num && lu != 0) ? lu.toDouble() : null,
          f: 'stock:$n');
      if (findDup(it) != null) {
        items.add(it); // もうリストにある曲は addItems で弾かれる
        continue;
      }
      final dst = File('${pd.path}/$fn');
      if (!await dst.exists() && !await api.downloadStock(n, dst)) {
        fail++;
        continue;
      }
      items.add(it);
    }
    if (items.isNotEmpty) addItems(items);
    if (fail > 0) toast('$fail曲は取り込めませんでした');
  }

  // true = このスマホのリストが正 (一度サーバーから読み込めた後)。サーバーは控え
  bool _master = false;

  // 起動時はスマホのリストをそのまま使う。サーバーから読むのは初回と、手動の読み込みだけ
  Future<bool> reload({bool fromServer = false}) async {
    loading = true;
    error = null;
    _notify();
    SharedPreferences? prefs;
    Map<String, dynamic>? local;
    try {
      prefs = await SharedPreferences.getInstance();
      _master = prefs.getBool('master') ?? false;
      final c = prefs.getString('state');
      if (c != null) local = (jsonDecode(c) as Map).cast<String, dynamic>();
    } catch (_) {}
    bool hasPls(Map<String, dynamic>? m) =>
        m != null && m['pls'] is List && (m['pls'] as List).isNotEmpty;
    Map<String, dynamic>? j = local;
    var pulled = false;
    if (fromServer || !_master || !hasPls(local)) {
      try {
        final r = await api.loadState();
        _master = true;
        await prefs?.setBool('master', true);
        if (hasPls(r)) {
          j = r;
          pulled = true;
        }
      } catch (e) {
        error = 'サーバーに接続できません';
      }
    }
    if (pulled) _saveT?.cancel();
    // 手動の読み込みに失敗したときは、今のリストをそのまま残す
    if (fromServer && !pulled) {
      loading = false;
      _notify();
      return false;
    }
    S = AppState.fromJson(j ?? {});
    _ensureDefault();
    if (pulled) {
      try {
        await prefs?.setString('state', jsonEncode(S.toJson()));
        await prefs?.setBool('pending', false);
      } catch (_) {}
    }
    stateReady = hasPls(j);
    loading = false;
    _notify();
    unawaited(off.requestSync());
    unawaited(pushPending());
    return true;
  }

  // 圏外で送れなかったリストの控えを、つながったときに送る
  Future<void> pushPending() async {
    if (!_master || !stateReady) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!(prefs.getBool('pending') ?? false)) return;
      await api.saveState(S.toJson());
      await prefs.setBool('pending', false);
    } catch (_) {}
  }

  Future<void> setBase(String s) async {
    var b = s.replaceAll(RegExp('[\'"`\\s]'), '');
    if (b.isEmpty) b = kDefaultBase;
    if (!b.contains('://')) b = b.contains('.ts.net') ? 'https://$b' : 'http://$b';
    while (b.endsWith('/')) {
      b = b.substring(0, b.length - 1);
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('base', b);
    api.base = b;
    Pmd.serverBase = b;
    await reload();
  }

  void saveSoon() => _save();

  // SoundFont を替えたとき、MIDI/.MUS の曲の作り置き(WAV/AAC)を消して、次の再生で作り直す
  // [onlyStale] のときは、頭の無音を詰める前(v66より前)に作った曲だけ。戻り値は作り直す曲数
  Future<int> resetMidiRenders({bool onlyStale = false}) async {
    final pd = off.phoneDir;
    if (pd == null) return 0;
    var n = 0;
    final seen = <String>{};
    for (final pl in S.pls) {
      for (final it in pl.items) {
        if (!it.isPhone) continue;
        final fn = it.p.substring(6);
        if (!seen.add(fn) || !Pmd.isMidiSrc(pd, fn)) continue;
        final dot = fn.lastIndexOf('.');
        final stem = dot > 0 ? fn.substring(0, dot) : fn;
        if (onlyStale) {
          // 変換済みでないもの・もう詰めてあるものは、そのまま
          if (Pmd.trimDone(pd, stem)) continue;
          if (!File('${pd.path}/$stem.wav').existsSync() &&
              !File('${pd.path}/$stem.m4a').existsSync()) continue;
        }
        n++;
        for (final ext in const ['wav', 'm4a']) {
          try {
            await File('${pd.path}/$stem.$ext').delete();
          } catch (_) {}
        }
        if (!fn.toLowerCase().endsWith('.wav')) replacePhoneFile(it.p, 'local:$stem.wav');
      }
    }
    return n;
  }

  // .nsf の鳴らし方を NSFPlay に替えたので、前の作り置きと音量の測定値を一度だけ捨てる
  Future<void> resetNsfRenders(SharedPreferences prefs) async {
    final pd = off.phoneDir;
    if (pd == null || prefs.getBool('nsfplay') == true) return;
    final seen = <String>{};
    for (final pl in S.pls) {
      for (var i = 0; i < pl.items.length; i++) {
        final it = pl.items[i];
        if (!it.isPhone) continue;
        final fn = it.p.substring(6);
        final dot = fn.lastIndexOf('.');
        final stem = dot > 0 ? fn.substring(0, dot) : fn;
        if (!Pmd.isNsf(Pmd.srcFile(pd, stem).path)) continue;
        if (seen.add(stem)) {
          for (final ext in const ['wav', 'm4a']) {
            try {
              await File('${pd.path}/$stem.$ext').delete();
            } catch (_) {}
          }
        }
        pl.items[i] = Item(u: it.u, p: 'local:$stem.wav', m: null, t: it.t, l: it.l, f: it.f);
      }
    }
    await prefs.setBool('nsfplay', true);
    if (seen.isNotEmpty) {
      _save();
      _notify();
    }
  }

  // スマホ内ファイルの名前が変わったとき (圧縮して .m4a になったとき) に、全リストの曲を差し替える
  void replacePhoneFile(String oldP, String newP) {
    for (final pl in S.pls) {
      for (var i = 0; i < pl.items.length; i++) {
        final it = pl.items[i];
        if (it.p == oldP) {
          pl.items[i] = Item(u: it.u, p: newP, m: it.m, t: it.t, l: it.l, f: it.f);
        }
      }
    }
    _save();
    _notify();
  }

  void _save() {
    _saveT?.cancel();
    _saveT = Timer(const Duration(milliseconds: 500), () async {
      final js = S.toJson();
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('state', jsonEncode(js));
        await prefs.setBool('pending', true);
      } catch (_) {}
      unawaited(off.requestSync());
      unawaited(off.gcPhone());
      // 一度もサーバーを読めていないうちは、控えを上書きしない
      if (!_master) return;
      try {
        await api.saveState(js);
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('pending', false);
      } catch (_) {}
    });
  }

  // ---------------- 再生
  List<String> _buildOrder(PList pl, String? first) {
    final us = pl.items.map((i) => i.u).toList();
    if (!S.shuffle) return us;
    final rest = us.where((u) => u != first).toList()..shuffle(_rnd);
    return us.contains(first) ? [first!, ...rest] : rest;
  }

  Future<void> _setGain(double g) async {
    gainDb = g;
    var v = pow(10, g / 20).toDouble();
    if (v > 1) v = 1.0;
    if (v < 0) v = 0.0;
    if (_ducked) v *= 0.3;
    await player.setVolume(v);
  }

  Future<void> playItem(String plId, String u) async {
    final pl = _pl(plId);
    if (pl == null) return;
    final idx = pl.items.indexWhere((x) => x.u == u);
    if (idx < 0) return;
    final it = pl.items[idx];
    final changed = playPl != plId;
    playPl = plId;
    playU = u;
    if (changed || !order.contains(u)) order = _buildOrder(pl, u);
    final my = ++_seq;
    mediaItem.add(MediaItem(id: it.u, title: it.t, album: pl.name, artist: pl.name));
    _pushState();
    _notify();
    Pmd.focus(off.phoneDir, it.isPhone ? it.p.substring(6) : null);
    final sw = Stopwatch()..start();
    try {
      // 前の曲はすぐ黙らせる (一時停止にすると通知が消えることがあるので、音量だけ0にする)
      await player.setVolume(0);
      if (my != _seq) return;
      final net = await Net.allowed();
      String? local;
      StreamAudioSource? growing; // 変換しながら鳴らす音源
      if (it.isPhone) {
        final o = await Pmd.open(off.phoneDir, it.p.substring(6));
        local = o.path;
        growing = o.source;
      }
      if (my != _seq) return;
      if (growing == null) local ??= off.localPath(it);
      final tReady = sw.elapsedMilliseconds;
      var g = 0.0;
      if (S.norm) {
        final mk = '$plId:${pl.items.length}';
        if (plId != kAllId && _measKey != mk) {
          _measKey = mk;
          unawaited(api.measureList(plId));
        }
        // 音量の問い合わせが長引くときは待たずに鳴らし、答えが来てから直す
        final gf = _gainFor(it, pl, local != null || growing != null);
        var late = false;
        g = await gf.timeout(const Duration(milliseconds: 300), onTimeout: () {
          late = true;
          return gainDb;
        });
        if (my != _seq) return;
        if (late) {
          unawaited(gf.then((v) async {
            if (my != _seq) return;
            await _setGain(v);
            _notify();
          }));
        }
      }
      await _setGain(g);
      final tGain = sw.elapsedMilliseconds;
      Duration? dur;
      if (growing != null) {
        dur = await player.setAudioSource(growing);
      } else if (local != null) {
        try {
          dur = await player.setFilePath(local);
        } catch (_) {
          if (!net) rethrow;
          dur = await player.setUrl(api.fileUri(it).toString());
        }
      } else {
        // 保存していないサーバーの曲は、モバイル通信では鳴らさない
        if (!net) throw ApiError(Net.blockedMsg);
        dur = await player.setUrl(api.fileUri(it).toString());
      }
      if (my != _seq) return;
      _loadedSeq = my;
      // 遅かったときだけ内訳を出す (原因を調べるため)
      final tAll = sw.elapsedMilliseconds;
      if (tAll >= 700) {
        String s(int ms) => (ms / 1000).toStringAsFixed(1);
        toast('切替 ${s(tAll)}秒（準備${s(tReady)} 音量${s(tGain - tReady)} 読込${s(tAll - tGain)}）'
            '${local == null && growing == null ? ' サーバーから' : ''}');
      }
      if (dur != null) {
        mediaItem.add(MediaItem(
            id: it.u, title: it.t, album: pl.name, artist: pl.name, duration: dur));
      }
      unawaited(player.play());
      _pushState();
      _notify();
      unawaited(Pmd.trim(off.phoneDir, it.p.substring(6)));
      unawaited(_prepNext());
    } catch (e) {
      if (my != _seq) return;
      if (e is ApiError && e.msg == Net.blockedMsg) {
        _onError(Net.blockedMsg);
      } else {
        _onError();
      }
    }
  }

  String _measKey = '';

  final Map<String, double> _refCache = {}; // リストID:曲数 → サーバーが返した基準(一番小さい音量)

  Future<void> _refreshRef(Item it, PList pl, double l) async {
    try {
      final j = await api.gainInfo(it, pl.id, 6, it.isPhone ? l : null);
      final r = j == null ? null : j['ref'];
      if (r is num && r != 0) _refCache['${pl.id}:${pl.items.length}'] = r.toDouble();
    } catch (_) {}
  }

  // リスト内で一番小さい曲に揃える補正値(dB, 0以下)。サーバーに届かないときは端末内の測定値で計算する
  Future<double> _gainFor(Item it, PList pl, bool isLocal) async {
    double? lu(Item x) => x.isPhone ? x.l : off.localLufs(x);
    final l = lu(it);
    if (pl.id == kAllId) {
      // 全リスト再生: サーバーは「リストごとの基準」しか知らないので、端末で分かる音量だけで揃える
      if (l == null) return 0.0;
      var ref0 = l;
      for (final x in pl.items) {
        final v = lu(x);
        if (v != null && v < ref0) ref0 = v;
      }
      return max(-30.0, min(0.0, ref0 - l));
    }
    if (it.isPhone && l == null) return 0.0; // まだ測定前のスマホ内の曲は補正なし
    final allLocal = pl.items.every((x) => (x.isPhone && x.l == null) || lu(x) != null);
    if (isLocal && l != null) {
      // 保存済みの曲は、サーバーを待たずに端末内の値で決める (車など圏外で曲送りが遅れないように)。
      // サーバーが知っている基準(リスト全体で一番小さい音量)は、前に聞けたぶんを使い、裏で更新しておく
      if (!allLocal) unawaited(_refreshRef(it, pl, l));
      var ref = l;
      for (final x in pl.items) {
        final v = lu(x);
        if (v != null && v < ref) ref = v;
      }
      // 全曲の音量が端末にそろっていれば端末の値だけで決める (外した曲の古い基準を使わない)
      final c = allLocal ? null : _refCache['${pl.id}:${pl.items.length}'];
      if (c != null && c < ref) ref = c;
      return max(-30.0, min(0.0, ref - l));
    }
    if (!(isLocal && l != null && allLocal)) {
      final j = await api.gainInfo(it, pl.id, isLocal ? 2 : 10, it.isPhone ? l : null);
      if (j != null) {
        final g = j['gain'];
        return g is num ? g.toDouble() : 0.0;
      }
    }
    if (l == null) return 0.0;
    var ref = l;
    for (final x in pl.items) {
      final v = lu(x);
      if (v != null && v < ref) ref = v;
    }
    return max(-30.0, min(0.0, ref - l));
  }

  // 画面に出す基準の対象: 再生中のリスト (停止中は表示中のリスト)
  PList get normPl => _pl(playU == null ? null : playPl) ?? curPl;

  // 音量が分かっている曲を、小さい順に並べる (先頭が基準の曲)
  List<MapEntry<Item, double>> quietest(PList pl) {
    final l = <MapEntry<Item, double>>[];
    for (final x in pl.items) {
      final v = x.isPhone ? x.l : off.localLufs(x);
      if (v != null) l.add(MapEntry(x, v));
    }
    l.sort((a, b) => a.value.compareTo(b.value));
    return l;
  }

  // 次の2曲と前の1曲を、あらかじめ変換しておく (曲送りで待たないように)
  Future<void> _prepNext() async {
    final my = _seq;
    // 続けて曲送りしている間は始めない
    await Future.delayed(const Duration(milliseconds: 700));
    final pl = _pl(playPl);
    if (my != _seq || pl == null || pl.items.length < 2 || order.isEmpty) return;
    final n = order.length;
    final i = order.indexOf(playU ?? '');
    final done = <String>{playU ?? ''};
    for (final d in const [1, 2, -1]) {
      final u = order[(((i + d) % n) + n) % n];
      if (!done.add(u)) continue;
      final k = pl.items.indexWhere((x) => x.u == u);
      if (k < 0) continue;
      final it = pl.items[k];
      if (it.isPhone) {
        await Pmd.ensureWav(off.phoneDir, it.p.substring(6), cancellable: true);
      } else if (d == 1 && !off.has(it)) {
        if (S.norm) {
          unawaited(api.gainInfo(it, playPl == kAllId ? null : playPl));
        } else if (it.m != null && it.m!.isNotEmpty) {
          api.warm(it);
        }
      }
      if (my != _seq) return;
    }
  }

  Future<void> _step(int d) async {
    final pl = _pl(playPl);
    if (pl == null || pl.items.isEmpty) return;
    if (order.isEmpty) order = _buildOrder(pl, playU);
    final n = order.length;
    final i = order.indexOf(playU ?? '');
    for (var k = 1; k <= n; k++) {
      final nu = order[(((i + d * k) % n) + n) % n];
      // 全リスト再生中にどこかのリストから消された曲は飛ばす
      if (pl.items.any((x) => x.u == nu)) {
        await playItem(pl.id, nu);
        return;
      }
    }
  }

  void _onError([String msg = '再生できません']) {
    if (_errSeq == _seq) return;
    _errSeq = _seq;
    _err++;
    toast(msg);
    if (_err < 4) {
      Future.delayed(const Duration(milliseconds: 500), () => _step(1));
    } else {
      _err = 0;
      stop();
    }
  }

  Future<void> startViewed() async {
    final pl = curPl;
    if (pl.items.isEmpty) {
      toast('曲がありません');
      return;
    }
    final it = S.shuffle ? pl.items[_rnd.nextInt(pl.items.length)] : pl.items.first;
    order = [];
    if (pl.id == kAllId) allMode = true;
    await playItem(pl.id, it.u);
  }

  bool get _hasSource =>
      playU != null && player.processingState != ProcessingState.idle;

  Future<void> togglePlay() async {
    if (_hasSource && player.playing) {
      await pause();
      return;
    }
    if (_hasSource && playPl == S.cur) {
      unawaited(player.play());
      return;
    }
    await startViewed();
  }

  // 通知バー・ロック画面・ヘッドセットからの操作
  @override
  Future<void> play() async {
    if (_hasSource) {
      unawaited(player.play());
    } else {
      await startViewed();
    }
  }

  @override
  Future<void> pause() => player.pause();

  @override
  Future<void> stop() async {
    _seq++;
    await player.stop();
    playU = null;
    order = [];
    gainDb = 0;
    mediaItem.add(null);
    _notify();
    await super.stop();
  }

  @override
  Future<void> seek(Duration position) => player.seek(position);

  @override
  Future<void> skipToNext() async {
    if (playU != null) {
      await _step(1);
    } else {
      await startViewed();
    }
  }

  @override
  Future<void> skipToPrevious() async {
    if (playU == null) return;
    if (player.position > const Duration(seconds: 3)) {
      await player.seek(Duration.zero);
    } else {
      await _step(-1);
    }
  }

  void toggleShuffle() {
    S.shuffle = !S.shuffle;
    final pl = _pl(playPl);
    if (pl != null) order = _buildOrder(pl, playU);
    _save();
    _notify();
    toast(S.shuffle ? 'シャッフル ON' : 'シャッフル OFF');
  }

  void toggleViz() {
    S.viz = !S.viz;
    _save();
    _notify();
    toast(S.viz ? 'スペアナ ON' : 'スペアナ OFF');
  }

  Future<void> toggleNorm() async {
    S.norm = !S.norm;
    _save();
    _notify();
    toast(S.norm ? 'ノーマライズ ON' : 'ノーマライズ OFF');
    final it = nowItem;
    if (it == null) return;
    if (S.norm) {
      final pl = _pl(playPl);
      if (pl != null && pl.id != kAllId) unawaited(api.measureList(pl.id));
      final g = pl == null ? 0.0 : await _gainFor(it, pl, off.has(it));
      if (nowItem?.u == it.u) await _setGain(g);
    } else {
      await _setGain(0);
    }
    _notify();
  }

  // ---------------- リスト・曲の操作
  void selectPl(String id) {
    if (S.cur == id) return;
    S.cur = id;
    _save();
    _notify();
  }

  void newPl(String name) {
    final pl = PList(
        id: _uid(), name: name.trim().isEmpty ? 'リスト' : name.trim(), items: []);
    S.pls.add(pl);
    S.cur = pl.id;
    _save();
    _notify();
  }

  void renamePl(String name) {
    final n = name.trim();
    if (n.isEmpty) return;
    curPl.name = n;
    _save();
    _notify();
  }

  void toggleOffline() {
    final pl = curPl;
    pl.offline = !pl.offline;
    _save();
    _notify();
    toast(pl.offline ? 'スマホに保存: ON（Wi-Fiで保存します）' : 'スマホに保存: OFF（保存済みを削除します）');
  }

  void syncNow() {
    toast('保存を開始します');
    off.requestSync(force: true);
  }

  Future<void> clearPl() async {
    final pl = curPl;
    if (playPl == pl.id) await stop();
    pl.items = [];
    _save();
    _notify();
  }

  Future<void> deletePl() async {
    final pl = curPl;
    if (playPl == pl.id) await stop();
    final i = S.pls.indexOf(pl);
    S.pls.removeAt(i);
    if (S.pls.isEmpty) {
      S.pls.add(PList(id: _uid(), name: 'リスト1', items: []));
    }
    S.cur = S.pls[max(0, i - 1)].id;
    _save();
    _notify();
  }

  /// いまのリストに、同じ曲（パスが違ってもファイル名＋サイズが同じ）があればそれを返す
  Item? findDup(Item it, [PList? pl]) {
    final ks = it.dupKeys.toSet();
    for (final x in (pl ?? curPl).items) {
      if (x.dupKeys.any(ks.contains)) return x;
    }
    return null;
  }

  void addItems(List<Item> items) {
    final pl = curPl;
    if (pl.id == kAllId) {
      toast('全リストには追加できません。追加するリストを選んでください');
      return;
    }
    final seen = <String>{for (final x in pl.items) ...x.dupKeys};
    final add = <Item>[];
    var dup = 0;
    for (final x in items) {
      final ks = x.dupKeys;
      if (ks.any(seen.contains)) {
        dup++;
        continue;
      }
      seen.addAll(ks);
      add.add(Item(u: _uid(), p: x.p, m: x.m, t: x.t, l: x.l, f: x.f));
    }
    if (add.isEmpty) {
      if (dup > 0) toast('同じ曲がもうリストにあります（$dup曲）');
      return;
    }
    pl.items.addAll(add);
    if (playPl == pl.id && order.isNotEmpty) {
      final us = add.map((x) => x.u).toList();
      if (S.shuffle) us.shuffle(_rnd);
      order.addAll(us);
    }
    _save();
    _notify();
    toast(dup > 0
        ? '${add.length}曲を追加しました（同じ曲$dup曲はスキップ）'
        : '${add.length}曲を追加しました');
  }

  // スマホ内の音楽ファイルを選んで、いまのリストに追加する (アプリ内にコピーして保持)
  Future<void> addPhoneFiles() async {
    try {
      // MIDI(.mid)や .MUS も選べるように、種類で絞らずに選ぶ
      final r = await FilePicker.platform
          .pickFiles(type: FileType.any, allowMultiple: true);
      if (r == null) return;
      if (off.phoneDir == null) {
        toast('保存場所を用意できません');
        return;
      }
      final items = <Item>[];
      var skip = 0;
      for (final f in r.files) {
        final src = f.path;
        if (src == null) continue;
        final it = await addOneFile(src, f.name, f.size);
        if (it == null) {
          skip++;
        } else {
          items.add(it);
        }
      }
      unawaited(FilePicker.platform.clearTemporaryFiles().catchError((_) => null));
      if (skip > 0) toast('$skip個は曲として読めなかったので追加していません');
      if (items.isEmpty) return;
      addItems(items);
    } catch (e) {
      toast('追加できませんでした');
    }
  }

  // GBAのROMを、曲ごとの .agb に分ける（一時フォルダに作り、追加後は本体側にコピーが残る）
  Future<List<PlatformFile>> _gbaSongs(String romPath, String romName) async {
    final base = await getTemporaryDirectory();
    final dir = Directory('${base.path}/gba_scan/${_hash(romName)}');
    if (await dir.exists()) await dir.delete(recursive: true);
    await dir.create(recursive: true);
    if (await Pmd.scanGba(romPath, dir.path) <= 0) return [];
    final title = _stem(romName).replaceAll(RegExp(r'\s*\([^)]*\)'), '').trim();
    final out = <PlatformFile>[];
    await for (final e in dir.list()) {
      if (e is! File) continue;
      final n = e.uri.pathSegments.last.replaceAll('.agb', '');
      out.add(PlatformFile(
          name: '$title $n.agb', size: await e.length(), path: e.path));
    }
    out.sort((a, b) => a.name.compareTo(b.name));
    return out;
  }

  // ファミコンのROMや曲が複数入った .nsf を、曲ごとの .nsf に分ける
  Future<List<PlatformFile>> _nsfSongs(String path, String name) async {
    final base = await getTemporaryDirectory();
    final dir = Directory('${base.path}/nsf_scan/${_hash(name)}');
    if (await dir.exists()) await dir.delete(recursive: true);
    await dir.create(recursive: true);
    if (await Pmd.scanNsf(path, dir.path) <= 0) return [];
    final title = _stem(name).replaceAll(RegExp(r'\s*\([^)]*\)'), '').trim();
    final out = <PlatformFile>[];
    await for (final e in dir.list()) {
      if (e is! File) continue;
      final n = e.uri.pathSegments.last.replaceAll('.nsf', '');
      out.add(PlatformFile(
          name: '$title $n.nsf', size: await e.length(), path: e.path));
    }
    out.sort((a, b) => a.name.compareTo(b.name));
    return out;
  }

  // PMD(PC-98のFM音源曲)を選んで、WAVに変換していまのリストに追加する。
  // 音色ファイル(.PPC/.P86 とドラムの 2608_*.WAV)も一緒に選べば、アプリ内に保存される。
  Future<void> addPmdFiles() async {
    try {
      final r = await FilePicker.platform
          .pickFiles(type: FileType.any, allowMultiple: true);
      if (r == null) return;
      final pd = off.phoneDir;
      if (pd == null) {
        toast('保存場所を用意できません');
        return;
      }
      // .com / .bin / .drv はゲームの音楽ドライバ(WM: MUSIC.COM, PAI: S20S_4.BIN, ファルコム: FALOPNA.DRV)
      // .sf2 は MIDI用の音色（SoundFont）。入れれば同梱の GeneralUser GS より優先される
      const companionExts = {'ppc', 'p86', 'pzi', 'pvi', 'pps', 'ppz', 'wav', 'com', 'bin', 'drv', 'sf2'};
      final songs = <PlatformFile>[];
      var saved = 0;
      var badRom = 0;
      for (final f in r.files) {
        final src = f.path;
        if (src == null) continue;
        final ext = f.name.contains('.') ? f.name.split('.').last.toLowerCase() : '';
        if (ext == 'gba') {
          // ROMから長さでBGMらしい曲だけを取り出して、.agb の曲として足す
          toast('ROMから曲を探しています…');
          final found = await _gbaSongs(src, f.name);
          if (found.isEmpty) badRom++;
          songs.addAll(found);
        } else if (ext == 'nes' || ext == 'nsf') {
          toast('曲を取り出しています…');
          final found = await _nsfSongs(src, f.name);
          if (found.isEmpty) badRom++;
          songs.addAll(found);
        } else if (Pmd.isSong(f.name)) {
          songs.add(f);
        } else if (ext == 'sf2') {
          await Pmd.addSoundFont(src, f.name);
          await resetMidiRenders();
          saved++;
        } else if (companionExts.contains(ext)) {
          await Pmd.saveCompanion(src, f.name);
          saved++;
        }
      }
      final items = <Item>[];
      var fail = 0;
      String? lastErr;

      for (var i = 0; i < songs.length; i++) {
        final f = songs[i];
        if (f.name.toLowerCase().endsWith('.wm') && !await Pmd.hasWmDriver()) {
          fail++;
          lastErr = 'WMの曲にはゲームの MUSIC.COM も一緒に選んでください';
          continue;
        }
        if (f.name.toLowerCase().endsWith('.pai') && !await Pmd.hasPaiDriver()) {
          fail++;
          lastErr = 'PAIの曲にはゲームの S20S_4.BIN も一緒に選んでください';
          continue;
        }
        if (f.name.toLowerCase().endsWith('.fal') && !await Pmd.hasFalDriver()) {
          fail++;
          lastErr = 'ファルコムの曲（.FAL）には FALOPNA.DRV も一緒に選んでください';
          continue;
        }
        if (!await Pmd.probe(f.path!)) {
          fail++;
          lastErr = Pmd.isMidi(f.name)
              ? 'MIDI/MUSとして読めませんでした'
              : Pmd.isDew(f.name) ? '.dew として読めませんでした' : Pmd.isBfm(f.name) ? '.bfm として読めませんでした' : Pmd.isAgb(f.name) ? '.agb として読めませんでした' : Pmd.isNsf(f.name) || Pmd.isSpc(f.name) ? '.nsf/.spc として読めませんでした' : 'PMDとして読めませんでした';
          continue;
        }
        final stem = _hash('pmd|${f.name}|${f.size}');
        final cand = Item(u: _uid(), p: 'local:$stem.wav', m: null, t: _stem(f.name),
            f: '${f.name.toLowerCase()}|${f.size}');
        if (findDup(cand) != null) {
          items.add(cand); // 同じ曲は addItems でスキップされる
          continue;
        }
        try {
          await Pmd.addSource(pd, f.path!, stem);
        } catch (_) {
          fail++;
          lastErr = '保存できませんでした';
          continue;
        }
        items.add(cand);
      }
      unawaited(FilePicker.platform.clearTemporaryFiles().catchError((_) => null));
      if (items.isNotEmpty) addItems(items);
      if (badRom > 0 && songs.isEmpty) {
        toast('このROMは対応していないか、BGMが見つかりませんでした');
      } else if (fail > 0) {
        toast('$fail曲を変換できませんでした: $lastErr');
      } else if (items.isEmpty && saved > 0) {
        toast('音色ファイル$saved個を保存しました');
      } else if (items.isEmpty) {
        toast('PMDの曲が選ばれていません');
      }
    } catch (e) {
      toast('PMDを追加できませんでした');
    }
  }

  /// いまのリストで重複している曲（2曲目以降）を返す。再生中の曲があればそれを残す
  List<Item> findDupsInPl() {
    final pl = curPl;
    final drop = <Item>[];
    // 再生中の曲を先に見て、それが残るようにする
    final items = [...pl.items];
    if (playPl == pl.id && playU != null) {
      final i = items.indexWhere((x) => x.u == playU);
      if (i > 0) items.insert(0, items.removeAt(i));
    }
    final seen = <String>{};
    for (final x in items) {
      final ks = x.dupKeys;
      if (ks.any(seen.contains)) drop.add(x);
      seen.addAll(ks);
    }
    return drop;
  }

  /// 重複している曲をまとめてリストから消す。消した数を返す
  Future<int> removeDups(List<Item> drop) async {
    final pl = curPl;
    final us = drop.map((x) => x.u).toSet();
    if (us.isEmpty) return 0;
    final before = pl.items.length;
    final playingGone = playPl == pl.id && us.contains(playU);
    pl.items.removeWhere((x) => us.contains(x.u));
    if (playPl == pl.id) order = order.where((x) => !us.contains(x)).toList();
    _save();
    if (playingGone) {
      await stop();
    } else {
      _notify();
    }
    return before - pl.items.length;
  }

  /// 全リストの曲（us）を、全部のリストから消す。同じ曲は別のリストのコピーも消える
  Future<int> _delAll(Set<String> us) async {
    final all = _allList();
    final keys = <String>{
      for (final x in all.items) if (us.contains(x.u)) x.dupKeys.first
    };
    if (keys.isEmpty) return 0;
    // 全リスト再生中に今の曲を消すなら、次の曲へ進める
    String? nu;
    var wasPlaying = false;
    final playingGone = playPl == kAllId && playU != null && us.contains(playU);
    if (playingGone) {
      wasPlaying = player.playing;
      final o = order.isNotEmpty ? order : _buildOrder(all, playU);
      final k = o.indexOf(playU!);
      for (var j = 1; j < o.length; j++) {
        final c = o[(k + j) % o.length];
        if (!us.contains(c) && all.items.any((x) => x.u == c)) {
          nu = c;
          break;
        }
      }
    }
    var n = 0;
    for (final p in List<PList>.from(S.pls)) {
      final gone = <String>{
        for (final x in p.items) if (keys.contains(x.dupKeys.first)) x.u
      };
      if (gone.isEmpty) continue;
      n += await removeMany(p.id, gone);
    }
    order = order.where((x) => !us.contains(x)).toList();
    if (playingGone) {
      if (nu != null && wasPlaying) {
        _notify();
        await playItem(kAllId, nu);
      } else {
        await stop();
      }
    } else {
      _notify();
    }
    return keys.length;
  }

  Future<void> delItem(String plId, String u) async {
    if (plId == kAllId) {
      await _delAll({u});
      return;
    }
    final pl = _pl(plId);
    if (pl == null) return;
    final i = pl.items.indexWhere((x) => x.u == u);
    if (i < 0) return;
    if (playPl == plId && playU == u) {
      final wasPlaying = player.playing;
      String? nu;
      if (pl.items.length > 1) {
        final o = order.isNotEmpty ? order : _buildOrder(pl, u);
        final k = o.indexOf(u);
        final cand = o[(k + 1) % o.length];
        if (cand != u) nu = cand;
      }
      pl.items.removeAt(i);
      order = order.where((x) => x != u).toList();
      _save();
      if (nu != null && wasPlaying) {
        _notify();
        await playItem(plId, nu);
      } else {
        await stop();
      }
      return;
    }
    pl.items.removeAt(i);
    if (playPl == plId) order = order.where((x) => x != u).toList();
    _save();
    _notify();
  }

  /// 選んだ曲（us）をリストから消す。keepOnly=true なら「選んだ曲以外」を消す。消した数を返す
  Future<int> removeMany(String plId, Set<String> us, {bool keepOnly = false}) async {
    if (plId == kAllId) return keepOnly ? 0 : await _delAll(us);
    final pl = _pl(plId);
    if (pl == null) return 0;
    final drop = <String>{
      for (final x in pl.items) if (keepOnly ? !us.contains(x.u) : us.contains(x.u)) x.u
    };
    if (drop.isEmpty) return 0;
    final before = pl.items.length;
    final playingGone = playPl == plId && drop.contains(playU);
    pl.items.removeWhere((x) => drop.contains(x.u));
    if (playPl == plId) order = order.where((x) => !drop.contains(x)).toList();
    _save();
    if (playingGone) {
      await stop();
    } else {
      _notify();
    }
    return before - pl.items.length;
  }

  /// 選んだ曲（us）をまとめて別のリストへ移動／コピー。同じ曲が移動先にあれば追加しない
  Future<void> moveMany(String srcId, Set<String> us, String destId, {bool copy = false}) async {
    final src = _pl(srcId);
    final dst = _pl(destId);
    if (src == null || dst == null || srcId == destId || us.isEmpty) return;
    var added = 0, skipped = 0;
    for (final it in List<Item>.from(src.items)) {
      if (!us.contains(it.u)) continue;
      if (dst.items.any((x) => x.dupKeys.any(it.dupKeys.contains))) {
        skipped++;
        continue;
      }
      dst.items.add(Item(u: _uid(), p: it.p, m: it.m, t: it.t, l: it.l, f: it.f));
      if (playPl == dst.id && order.isNotEmpty) order.add(dst.items.last.u);
      added++;
    }
    if (copy) {
      _save();
      _notify();
    } else {
      await removeMany(srcId, us);
    }
    final word = copy ? 'コピー' : '移動';
    toast('「${dst.name}」へ$added曲を$word'
        '${skipped > 0 ? '（同じ曲$skipped曲は追加せず${copy ? '' : '、元から消しました'}）' : ''}');
  }

  /// 曲を別のリストへ移動（copy=true ならコピー）。同じ曲が移動先にあれば追加せず、移動のときは元から消すだけ
  Future<void> moveItem(String srcId, String u, String destId, {bool copy = false}) async {
    final src = _pl(srcId);
    final dst = _pl(destId);
    if (src == null || dst == null || srcId == destId) return;
    final i = src.items.indexWhere((x) => x.u == u);
    if (i < 0) return;
    final it = src.items[i];
    final dup = dst.items.any((x) => x.dupKeys.any(it.dupKeys.contains));
    if (!dup) {
      dst.items.add(Item(u: _uid(), p: it.p, m: it.m, t: it.t, l: it.l, f: it.f));
      if (playPl == dst.id && order.isNotEmpty) order.add(dst.items.last.u);
    }
    if (copy) {
      _save();
      _notify();
      toast(dup ? '「${dst.name}」に同じ曲があるのでコピーしませんでした' : '「${dst.name}」にコピーしました');
      return;
    }
    // 移動: 追加してから元のリストから消す（再生中の曲なら次の曲へ進む）
    await delItem(srcId, u);
    toast(dup ? '「${dst.name}」に同じ曲があるので、元のリストから消しました' : '「${dst.name}」へ移動しました');
  }
}

// ------------------------------------------------------------ 画面の部品 (ダッシュボード風)
// 省電力: 画面の動き(スペアナ・流れる曲名)は約30fpsに抑え、アプリが見えていないときは止める
// (画面のリフレッシュレート(最大120Hz)ごとに描き直すと電池を食うため)
class LowFps with WidgetsBindingObserver {
  LowFps(this.onTick) {
    WidgetsBinding.instance.addObserver(this);
    final st = WidgetsBinding.instance.lifecycleState;
    _visible = st == null || st == AppLifecycleState.resumed;
  }
  final VoidCallback onTick;
  static const Duration period = Duration(milliseconds: 33);
  Timer? _t;
  bool _want = false;
  bool _visible = true;
  bool get isRunning => _want;
  void start() {
    _want = true;
    _apply();
  }

  void stop() {
    _want = false;
    _apply();
  }

  void _apply() {
    final run = _want && _visible;
    if (run && _t == null) {
      _t = Timer.periodic(period, (_) => onTick());
    } else if (!run && _t != null) {
      _t!.cancel();
      _t = null;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _visible = state == AppLifecycleState.resumed;
    _apply();
  }

  void dispose() {
    stop();
    WidgetsBinding.instance.removeObserver(this);
  }
}

// 長い曲名を右から左へ流して全部見せる (収まるときは固定表示。run=false なら流さない)
class Marquee extends StatefulWidget {
  const Marquee(this.text, {super.key, required this.style, this.run = true});
  final String text;
  final bool run;
  final TextStyle style;
  @override
  State<Marquee> createState() => _MarqueeState();
}

class _MarqueeState extends State<Marquee> {
  static const double _gap = 56;
  static const double _speed = 45; // px/秒
  static const double _pause = 1.5; // 秒 (先頭で止まる)
  late final LowFps _fps = LowFps(() {
    if (mounted) setState(() {});
  });
  final Stopwatch _sw = Stopwatch();
  double _travel = 0;

  @override
  void dispose() {
    _fps.dispose();
    super.dispose();
  }

  void _setup(double textW) {
    final travel = textW + _gap;
    if ((travel - _travel).abs() < 0.5 && _fps.isRunning) return;
    _travel = travel;
    _sw
      ..reset()
      ..start();
    _fps.start();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final tp = TextPainter(
        text: TextSpan(text: widget.text, style: widget.style),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout();
      final w = tp.width;
      final h = tp.height;
      if (w <= box.maxWidth || !widget.run) {
        if (_fps.isRunning) _fps.stop();
        _travel = 0;
        return Text(widget.text,
            maxLines: 1, softWrap: false, overflow: TextOverflow.clip, style: widget.style);
      }
      _setup(w);
      final total = _travel / _speed + _pause;
      return SizedBox(
        height: h,
        child: ClipRect(
          child: Builder(
            builder: (context) {
              final sec = (_sw.elapsedMilliseconds / 1000.0) % total;
              final t = sec <= _pause ? 0.0 : (sec - _pause) / (total - _pause);
              return OverflowBox(
                alignment: Alignment.centerLeft,
                minWidth: 0,
                maxWidth: double.infinity,
                child: Transform.translate(
                  offset: Offset(-_travel * t, 0),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(widget.text, maxLines: 1, softWrap: false, style: widget.style),
                      const SizedBox(width: _gap),
                      Text(widget.text, maxLines: 1, softWrap: false, style: widget.style),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      );
    });
  }
}

class Dbl extends StatelessWidget {
  const Dbl({super.key, required this.child, this.pad = const EdgeInsets.all(10)});
  final Widget child;
  final EdgeInsets pad;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: Color(0xFF4A4A4A), width: 1))),
      padding: pad,
      child: child,
    );
  }
}

class RBtn extends StatelessWidget {
  const RBtn(
    this.label, {
    super.key,
    this.onTap,
    this.bg = kBtn,
    this.fg = Colors.black,
    this.border,
    this.bevel = false,
    this.plain = false,
    this.fontSize = 15,
    this.pad = const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
  });
  final String label;
  final VoidCallback? onTap;
  final Color bg;
  final Color fg;
  final Color? border;
  final bool bevel; // true = 選択中・主要ボタン（シアン）
  final bool plain; // true = [ ] を付けない。bevel と一緒だと反転表示
  final double fontSize;
  final EdgeInsets pad;

  @override
  Widget build(BuildContext context) {
    // 旧デザインの指定（塗りつぶし）を、枠と文字の色に読み替える
    Color text;
    Color line;
    if (bevel) {
      text = kCyan;
      line = kCyan;
    } else if (bg == const Color(0xFFB00000)) {
      text = kRed;
      line = kRed;
    } else if (bg == const Color(0xFFB35900)) {
      text = const Color(0xFFFFA040);
      line = const Color(0xFFFFA040);
    } else if (bg == kBtn) {
      if (fg == Colors.black) {
        text = kTxt;
        line = const Color(0xFF8A8A8A);
      } else if (fg == const Color(0xFF8A0000)) {
        text = kRed;
        line = kRed;
      } else {
        text = fg;
        line = fg;
      }
    } else {
      text = fg;
      line = border ?? const Color(0xFF5A5A5A);
    }
    final shown = plain ? label : (label.length <= 14 ? '[ $label ]' : '> $label');
    final rev = plain && bevel;
    return Material(
      color: rev ? kDirBlue : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Container(
          padding: pad,
          alignment: Alignment.center,
          child: Text(
            shown,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: rev ? Colors.black : text,
              fontSize: fontSize,
              fontWeight: bevel ? FontWeight.bold : FontWeight.normal,
              fontFamily: kMono,
            ),
          ),
        ),
      ),
    );
  }
}

/// メニューの1行（枠なし・左寄せ）。ターミナルの選択肢のような見た目
class MenuRow extends StatelessWidget {
  const MenuRow(this.label, this.onTap, {super.key, this.fg = kTxt});
  final String label;
  final VoidCallback onTap;
  final Color fg;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 11),
        child: Text('> $label', style: TextStyle(color: fg, fontSize: 14, fontFamily: kMono)),
      ),
    );
  }
}

/// メニューの見出し
class MenuHead extends StatelessWidget {
  const MenuHead(this.label, {super.key});
  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 2),
      child: Text('# $label', style: const TextStyle(color: kYellow, fontSize: 12, fontFamily: kMono)),
    );
  }
}

class StatCell extends StatelessWidget {
  const StatCell(this.label, this.on, this.onTap, {super.key});
  final String label;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 9),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(on ? '[x] $label' : '[ ] $label',
              maxLines: 1,
              style: TextStyle(
                  color: on ? kGreen : kMut,
                  fontSize: 14,
                  fontWeight: on ? FontWeight.bold : FontWeight.normal,
                  fontFamily: kMono)),
        ),
      ),
    );
  }
}

const TextStyle kTitle =
    TextStyle(color: kYellow, fontSize: 15, fontWeight: FontWeight.bold, fontFamily: kMono);
const TextStyle kPromptS = TextStyle(color: kPrompt, fontSize: 14, fontFamily: kMono);
const TextStyle kMutS = TextStyle(color: kMut, fontSize: 12, fontFamily: kMono);

// ------------------------------------------------------------ ダイアログ
Future<String?> promptText(BuildContext ctx, String title, String initial,
    {String ok = 'OK', String? hint}) {
  final ctl = TextEditingController(text: initial);
  return showDialog<String>(
    context: ctx,
    builder: (c) => AlertDialog(
      backgroundColor: kBg,
      shape: const RoundedRectangleBorder(side: BorderSide(color: kLine, width: 1.2)),
      title: Text(title, style: kTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: ctl,
            autofocus: true,
            style: const TextStyle(color: kTxt, fontFamily: kMono),
            decoration: const InputDecoration(
              enabledBorder: OutlineInputBorder(borderSide: BorderSide(color: kLine)),
              focusedBorder: OutlineInputBorder(borderSide: BorderSide(color: kCyan)),
            ),
          ),
          if (hint != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(hint, style: kMutS),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c),
          child: const Text('キャンセル', style: TextStyle(color: kMut, fontFamily: kMono)),
        ),
        TextButton(
          onPressed: () => Navigator.pop(c, ctl.text),
          child: Text(ok,
              style: const TextStyle(
                  color: kCyan, fontFamily: kMono, fontWeight: FontWeight.bold)),
        ),
      ],
    ),
  );
}

Future<bool> confirmBox(BuildContext ctx, String msg) async {
  final r = await showDialog<bool>(
    context: ctx,
    builder: (c) => AlertDialog(
      backgroundColor: kBg,
      shape: const RoundedRectangleBorder(side: BorderSide(color: kLine, width: 1.2)),
      content: Text(msg, style: const TextStyle(color: kTxt, fontFamily: kMono)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c, false),
          child: const Text('いいえ', style: TextStyle(color: kMut, fontFamily: kMono)),
        ),
        TextButton(
          onPressed: () => Navigator.pop(c, true),
          child: const Text('はい',
              style: TextStyle(color: kRed, fontFamily: kMono, fontWeight: FontWeight.bold)),
        ),
      ],
    ),
  );
  return r == true;
}

// ------------------------------------------------------------ アプリ
class MusicApp extends StatelessWidget {
  const MusicApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'MUSIC',
      debugShowCheckedModeBanner: false,
      scaffoldMessengerKey: msgKey,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: kBg,
        fontFamily: kMono,
        useMaterial3: true,
        colorScheme: const ColorScheme.dark(primary: kCyan, surface: kBg),
      ),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final MusicHandler h = handler;
  final ScrollController _sc = ScrollController();
  // 複数選択（曲を長押しで開始）
  final Set<String> _sel = {};
  bool get _selMode => _sel.isNotEmpty;
  double? _drag;
  String? _lastU;

  @override
  void initState() {
    super.initState();
    h.init();
  }

  @override
  void dispose() {
    _sc.dispose();
    super.dispose();
  }

  void _ensureVisible() {
    final u = h.playU;
    if (u == _lastU) return;
    _lastU = u;
    final pl = h.curPl;
    if (u == null || h.playPl != pl.id || !_sc.hasClients) return;
    final i = pl.items.indexWhere((e) => e.u == u);
    if (i < 0) return;
    final top = i * kRow;
    final pos = _sc.position;
    if (top < pos.pixels || top > pos.pixels + pos.viewportDimension - kRow) {
      _sc.animateTo(
        min(max(top - kRow * 2, 0.0), pos.maxScrollExtent),
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    }
  }

  Future<void> _settings() async {
    final net = await h.off.netInfo();
    final use = await h.off.usage();
    if (!mounted) return;
    final ctl = TextEditingController(text: h.api.base);
    final r = await showDialog<String>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setD) => AlertDialog(
          backgroundColor: kBg,
          shape: const RoundedRectangleBorder(side: BorderSide(color: kLine, width: 1)),
          title: const Text('# 設定', style: kTitle),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('# サーバーのアドレス', style: TextStyle(color: kYellow, fontSize: 12, fontFamily: kMono)),
                const SizedBox(height: 4),
                TextField(
                  controller: ctl,
                  style: const TextStyle(color: kTxt, fontFamily: kMono, fontSize: 14),
                  decoration: const InputDecoration(
                    isDense: true,
                    enabledBorder: OutlineInputBorder(borderSide: BorderSide(color: kLine)),
                    focusedBorder: OutlineInputBorder(borderSide: BorderSide(color: kCyan)),
                  ),
                ),
                const SizedBox(height: 4),
                const Text('例: http://100.102.7.80:5000', style: kMutS),
                const SizedBox(height: 14),
                const Text('# モバイル通信', style: TextStyle(color: kYellow, fontSize: 12, fontFamily: kMono)),
                const SizedBox(height: 4),
                StatCell(Net.block ? '使わない（Wi-Fiだけ）' : '使う', !Net.block, () async {
                  await Net.setBlock(!Net.block);
                  setD(() {});
                }),
                const SizedBox(height: 14),
                const Text('# 状態', style: TextStyle(color: kYellow, fontSize: 12, fontFamily: kMono)),
                const SizedBox(height: 4),
                Text(
                    '通知サービス: ${svcError != null ? '異常 $svcError' : 'OK'}\n'
                    '${h.off.summary}\n$use\n通信: $net',
                    style: kMutS),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('閉じる', style: TextStyle(color: kMut, fontFamily: kMono)),
            ),
            TextButton(
              onPressed: () => Navigator.pop(c, ctl.text),
              child: const Text('保存',
                  style: TextStyle(color: kCyan, fontFamily: kMono, fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
    if (r != null && r.trim() != h.api.base) await h.setBase(r);
  }

  Future<void> _newPl() async {
    final r = await promptText(context, '# 新しいリスト', 'リスト${h.S.pls.length + 1}',
        ok: '作成');
    if (r != null) h.newPl(r);
  }

  // MIDIの音色（SoundFont）を選ぶ・足す・消す
  Future<void> _menuSf() async {
    final list = await Pmd.soundFonts();
    for (final n in await h.api.sfList()) {
      list.add('${Pmd.serverPrefix}$n');
    }
    final cur = await Pmd.currentSoundFont();
    if (cur.startsWith(Pmd.serverPrefix) && !list.contains(cur)) list.add(cur);
    if (!mounted) return;
    Widget mi(BuildContext c, String label, String key, {Color fg = Colors.black}) =>
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
          child: RBtn(label, fg: fg, onTap: () => Navigator.pop(c, key)),
        );
    String show(String n) => n == 'GeneralUser-GS.sf2'
        ? 'GeneralUser GS（同梱）'
        : n.startsWith(Pmd.serverPrefix)
            ? '${n.substring(Pmd.serverPrefix.length)}（サーバー）'
            : n;
    final a = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        backgroundColor: kBg,
        shape: const RoundedRectangleBorder(side: BorderSide(color: kLine, width: 1.2)),
        title: const Text('# MIDIの音色', style: kTitle),
        children: [
          for (final n in list) mi(c, '${n == cur ? '● ' : '○ '}${show(n)}', 'use:$n'),
          mi(c, '＋ .sf2 を追加（スマホ内から）', 'add'),
          if (cur != 'GeneralUser-GS.sf2' && !cur.startsWith(Pmd.serverPrefix))
            mi(c, '使っている音色を削除', 'del', fg: const Color(0xFF8A0000)),
          mi(c, '閉じる', 'x'),
        ],
      ),
    );
    if (!mounted || a == null || a == 'x') return;
    if (a.startsWith('use:')) {
      final n = a.substring(4);
      if (n == cur) return;
      await Pmd.selectSoundFont(n);
      await h.resetMidiRenders();
      toast(n.startsWith(Pmd.serverPrefix)
          ? 'MIDIの音色を「${show(n)}」にしました（オフラインのときはスマホ内の音色）'
          : 'MIDIの音色を「${show(n)}」にしました');
    } else if (a == 'add') {
      final r = await FilePicker.platform.pickFiles(type: FileType.any);
      final f = r?.files.single;
      if (f == null || f.path == null) return;
      if (!f.name.toLowerCase().endsWith('.sf2')) {
        toast('.sf2 のファイルを選んでください');
        return;
      }
      toast('音色をコピーしています…');
      try {
        await Pmd.addSoundFont(f.path!, f.name);
        await h.resetMidiRenders();
        toast('MIDIの音色を「${f.name}」にしました');
        unawaited(h.cleanCache());
      } catch (_) {
        toast('音色を保存できませんでした');
      }
    } else if (a == 'del') {
      if (await confirmBox(context, '「${show(cur)}」を削除しますか？（同梱の音色に戻ります）')) {
        await Pmd.deleteSoundFont(cur);
        await h.resetMidiRenders();
        toast('同梱の音色に戻しました');
      }
    }
  }

  // サーバーの hot_music に入れて変換済みの曲（ストック）から選んで取り込む
  Future<void> _menuStock() async {
    Map<String, dynamic> j;
    try {
      j = await h.api.stockList();
    } catch (_) {
      toast('サーバーに接続できません');
      return;
    }
    final all = [
      for (final e in (j['items'] as List? ?? const [])) (e as Map).cast<String, dynamic>()
    ];
    final wait = (j['wait'] as num?)?.toInt() ?? 0;
    if (!mounted) return;
    if (all.isEmpty) {
      toast(wait > 0
          ? '変換中です（残り$wait曲）。しばらくしてからもう一度開いてください'
          : 'ストックは空です（サーバーの hot_music に曲を入れてください）');
      return;
    }
    final sel = <String>{};
    final r = await showDialog<List<Map<String, dynamic>>>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          backgroundColor: kBg,
          shape: const RoundedRectangleBorder(side: BorderSide(color: kLine, width: 1.2)),
          title: Text('[ ストックから追加 ]${wait > 0 ? '\n変換待ち$wait曲' : ''}', style: kTitle),
          content: SizedBox(
            width: double.maxFinite,
            height: 360,
            child: ListView(
              children: [
                for (final e in all)
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    activeColor: kGreen,
                    checkColor: Colors.black,
                    value: sel.contains(e['n'].toString()),
                    onChanged: (v) => set(() {
                      final n = e['n'].toString();
                      if (v == true) {
                        sel.add(n);
                      } else {
                        sel.remove(n);
                      }
                    }),
                    title: Text(e['t'].toString(),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: kTxt, fontSize: 14, fontFamily: kMono)),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => set(() {
                if (sel.length == all.length) {
                  sel.clear();
                } else {
                  sel.addAll(all.map((e) => e['n'].toString()));
                }
              }),
              child: const Text('全選択', style: TextStyle(color: kMut, fontFamily: kMono)),
            ),
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('閉じる', style: TextStyle(color: kMut, fontFamily: kMono)),
            ),
            TextButton(
              onPressed: sel.isEmpty
                  ? null
                  : () => Navigator.pop(
                      c, [for (final e in all) if (sel.contains(e['n'].toString())) e]),
              child: Text('取り込む(${sel.length})',
                  style: const TextStyle(
                      color: kGreen, fontFamily: kMono, fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
    if (!mounted || r == null || r.isEmpty) return;
    toast('${r.length}曲を取り込んでいます…');
    await h.addStock(r);
  }

  // 曲を長押し: 別のリストへ移動／コピー
  Future<void> _menuItem(Item it) async {
    final others = h.S.pls.where((p) => p.id != h.curPl.id).toList();
    if (others.isEmpty) {
      toast('移動先のリストがありません（＋で新しいリストを作ってください）');
      return;
    }
    final srcId = h.curPl.id;
    Widget mi(BuildContext c, String label, String key) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
          child: RBtn(label, fg: Colors.black, onTap: () => Navigator.pop(c, key)),
        );
    final a = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        backgroundColor: kBg,
        shape: const RoundedRectangleBorder(side: BorderSide(color: kLine, width: 1.2)),
        title: Text(it.t, maxLines: 2, overflow: TextOverflow.ellipsis, style: kTitle),
        children: [
          mi(c, '別のリストへ移動', 'move'),
          mi(c, '別のリストへコピー', 'copy'),
          mi(c, '閉じる', 'x'),
        ],
      ),
    );
    if (!mounted || a == null || a == 'x') return;
    final dest = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        backgroundColor: kBg,
        shape: const RoundedRectangleBorder(side: BorderSide(color: kLine, width: 1.2)),
        title: Text(a == 'move' ? '# 移動先のリスト' : '# コピー先のリスト', style: kTitle),
        children: [
          for (final p in others) mi(c, p.name, p.id),
          mi(c, '閉じる', 'x'),
        ],
      ),
    );
    if (!mounted || dest == null || dest == 'x') return;
    await h.moveItem(srcId, it.u, dest, copy: a == 'copy');
  }

  Future<void> _menuPl() async {
    final isAll = h.curPl.id == kAllId;
    Widget row(BuildContext c, String label, String key, {Color fg = kTxt}) =>
        MenuRow(label, () => Navigator.pop(c, key), fg: fg);
    final a = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        backgroundColor: kBg,
        shape: const RoundedRectangleBorder(side: BorderSide(color: kLine, width: 1)),
        titlePadding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
        contentPadding: const EdgeInsets.only(bottom: 8),
        title: Text('# ${h.curPl.name}', style: kTitle),
        children: [
          const MenuHead('再生'),
          row(c, '全リストをシャッフル再生', 'all'),
          if (!isAll) ...[
            const MenuHead('追加'),
            row(c, 'ゲームの曲を追加（PMD・MIDI・nsf・spc ほか）', 'pmd'),
            row(c, 'スマホ内のファイルを追加', 'phone'),
            row(c, 'ストックから追加（変換済み）', 'stock'),
          ],
          const MenuHead('MIDI'),
          row(c, '音色（SoundFont）', 'sf'),
          row(c, '頭の無音を詰め直す（古い曲だけ）', 'trim'),
          MenuHead(isAll ? '全リスト' : 'このリスト'),
          if (!isAll) row(c, '名前を変更', 'ren'),
          if (!isAll) row(c, '重複チェック（同じ曲を消す）', 'dup'),
          if (!isAll) row(c, h.curPl.offline ? 'スマホに保存: ON（タップでOFF）' : 'スマホに保存: OFF（タップでON）', 'off'),
          if (!isAll && h.curPl.offline) row(c, '今すぐ保存（回線を問わない）', 'now'),
          row(c, 'サーバーの控えから読み込む', 'pull'),
          if (!isAll) ...[
            const MenuHead('消す'),
            row(c, '曲を全部消す', 'clr', fg: kRed),
            row(c, 'このリストを削除', 'del', fg: kRed),
          ],
          const SizedBox(height: 6),
          row(c, '閉じる', 'x', fg: kMut),
        ],
      ),
    );
    if (!mounted || a == null) return;
    if (a == 'all') {
      await h.playAllShuffle();
    } else if (a == 'ren') {
      final r = await promptText(context, '# 名前を変更', h.curPl.name, ok: '変更');
      if (r != null) h.renamePl(r);
    } else if (a == 'pull') {
      if (await confirmBox(context, 'すべてのリストを、サーバーの控えの内容に置き換えますか？')) {
        await h.stop();
        toast(await h.reload(fromServer: true) ? '読み込みました' : '読み込めませんでした');
      }
    } else if (a == 'net') {
      await Net.setBlock(!Net.block);
      toast(Net.block ? 'モバイル通信では通信しません' : 'モバイル通信でも通信します');
    } else if (a == 'phone') {
      h.addPhoneFiles();
    } else if (a == 'stock') {
      _menuStock();
    } else if (a == 'pmd') {
      h.addPmdFiles();
    } else if (a == 'sf') {
      await _menuSf();
    } else if (a == 'trim') {
      if (await confirmBox(context,
          '頭の無音を詰める前に作ったMIDIの曲だけ、作り置きを消します。次に再生したとき作り直します（サーバーの音色なら、サーバーにつながる所で再生してください）。')) {
        final n = await h.resetMidiRenders(onlyStale: true);
        toast(n == 0 ? '作り直す曲はありません' : '$n曲を作り直す形にしました');
      }
    } else if (a == 'dup') {
      final drop = h.findDupsInPl();
      if (drop.isEmpty) {
        toast('重複している曲はありません');
        return;
      }
      final names = drop.take(5).map((x) => '・${x.t}').join('\n');
      final more = drop.length > 5 ? '\n…ほか${drop.length - 5}曲' : '';
      if (await confirmBox(context,
          '同じ曲が${drop.length}曲あります。1つだけ残して消しますか？\n$names$more')) {
        final n = await h.removeDups(drop);
        toast('重複していた$n曲を消しました');
      }
    } else if (a == 'off') {
      h.toggleOffline();
    } else if (a == 'now') {
      h.syncNow();
    } else if (a == 'clr') {
      if (await confirmBox(context, '「${h.curPl.name}」の曲を全部消しますか？')) {
        await h.clearPl();
      }
    } else if (a == 'del') {
      if (await confirmBox(context, 'リスト「${h.curPl.name}」を削除しますか？')) {
        await h.deletePl();
      }
    }
  }

  void _openBrowser() {
    if (h.curPl.id == kAllId) {
      toast('全リストには追加できません。追加するリストを選んでください');
      return;
    }
    Navigator.push(
        context, MaterialPageRoute(builder: (_) => BrowserPage(h: h)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: kBg,
      body: SafeArea(
        child: AnimatedBuilder(
          animation: h.rev,
          builder: (context, _) {
            final pl = h.curPl;
            WidgetsBinding.instance.addPostFrameCallback((_) => _ensureVisible());
            return Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
              child: Column(
                children: [
                  _header(),
                  if (h.error != null) _errBox(),
                  const SizedBox(height: 8),
                  _nowBox(),
                  const SizedBox(height: 8),
                  _controls(),
                  const SizedBox(height: 8),
                  _tabs(pl),
                  if (pl.id == kAllId) _kindBar(),
                  const SizedBox(height: 8),
                  Expanded(child: _list(pl)),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _header() {
    return Row(
      children: [
        const Text('chako@home:~\$ music',
            style: TextStyle(
                color: kPrompt, fontSize: 16, fontWeight: FontWeight.normal, fontFamily: kMono)),
        const SizedBox(width: 4),
        Container(width: 9, height: 18, color: kGreen),
        const Spacer(),
        RBtn('追加', bevel: true, pad: const EdgeInsets.symmetric(horizontal: 14, vertical: 8), onTap: _openBrowser),
        const SizedBox(width: 6),
        RBtn('設定', bevel: true, pad: const EdgeInsets.symmetric(horizontal: 14, vertical: 8), onTap: _settings),
      ],
    );
  }

  Widget _errBox() {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Container(
        decoration: BoxDecoration(border: Border.all(color: kRed)),
        padding: const EdgeInsets.all(8),
        child: Row(
          children: [
            Expanded(
              child: Text('${h.error}',
                  style: const TextStyle(color: kRed, fontSize: 13, fontFamily: kMono)),
            ),
            RBtn('再接続', bevel: true, fontSize: 13, onTap: h.reload),
          ],
        ),
      ),
    );
  }

  Widget _nowBox() {
    final it = h.nowItem;
    return Dbl(
      pad: const EdgeInsets.fromLTRB(10, 8, 10, 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('chako@home:~\$ now', style: kPromptS),
          const SizedBox(height: 6),
          RepaintBoundary(child: Marquee(
            it?.t ?? '待機中',
            run: h.player.playing,
            style: TextStyle(
                color: it == null ? kMut : kGreen,
                fontSize: 17,
                fontWeight: FontWeight.bold,
                fontFamily: kMono),
          )),
          Text(h.subText, maxLines: 1, overflow: TextOverflow.ellipsis, style: kMutS),
          if (h.S.viz) RepaintBoundary(child: VizPanel(h: h, item: it)),
          _seekBar(),
        ],
      ),
    );
  }

  Widget _seekBar() {
    return StreamBuilder<Duration?>(
      stream: h.player.durationStream,
      builder: (context, ds) {
        final dur = ds.data ?? Duration.zero;
        return StreamBuilder<Duration>(
          stream: h.player.positionStream,
          builder: (context, ps) {
            final pos = ps.data ?? Duration.zero;
            final maxMs = max(dur.inMilliseconds, 1).toDouble();
            final cur =
                (_drag ?? pos.inMilliseconds.toDouble()).clamp(0.0, maxMs).toDouble();
            return Row(
              children: [
                Text(_fmt(Duration(milliseconds: cur.toInt())), style: kMutS),
                Expanded(
                  child: LayoutBuilder(builder: (context, cons) {
                    final on = dur != Duration.zero;
                    final w = max(cons.maxWidth, 1.0);
                    final frac = (cur / maxMs).clamp(0.0, 1.0).toDouble();
                    final n = max((w / 8.6).floor() - 3, 6);
                    final fill = (frac * n).round();
                    final bar = '[${'#' * fill}${'-' * (n - fill)}]';
                    double at(Offset o) => (o.dx / w).clamp(0.0, 1.0).toDouble() * maxMs;
                    Future<void> commit() async {
                      final v = _drag;
                      if (v != null) await h.seek(Duration(milliseconds: v.toInt()));
                      if (mounted) setState(() => _drag = null);
                    }

                    return GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapDown: on ? (d) => setState(() => _drag = at(d.localPosition)) : null,
                      onTapUp: on ? (_) => commit() : null,
                      onTapCancel: on ? () => setState(() => _drag = null) : null,
                      onHorizontalDragStart: on ? (d) => setState(() => _drag = at(d.localPosition)) : null,
                      onHorizontalDragUpdate: on ? (d) => setState(() => _drag = at(d.localPosition)) : null,
                      onHorizontalDragEnd: on ? (_) => commit() : null,
                      onHorizontalDragCancel: on ? () => setState(() => _drag = null) : null,
                      child: SizedBox(
                        height: 36,
                        child: Center(
                          child: Text(bar,
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.clip,
                              style: TextStyle(
                                  color: on ? kGreen : kMut, fontSize: 14, fontFamily: kMono)),
                        ),
                      ),
                    );
                  }),
                ),
                Text(_fmt(dur), style: kMutS),
              ],
            );
          },
        );
      },
    );
  }

  Widget _controls() {
    final playing = h.isPlaying;
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              flex: 12,
              child: RBtn('⏮', bg: kBg, fg: kTxt, border: kLine, onTap: h.skipToPrevious),
            ),
            const SizedBox(width: 6),
            Expanded(
              flex: 30,
              child: RBtn(playing ? '⏸ 一時停止' : '▶ 再生',
                  bg: const Color(0xFFB00000), fg: Colors.white, onTap: h.togglePlay),
            ),
            const SizedBox(width: 6),
            Expanded(
              flex: 22,
              child: RBtn('■ 停止',
                  bg: const Color(0xFFB35900), fg: Colors.white, onTap: h.stop),
            ),
            const SizedBox(width: 6),
            Expanded(
              flex: 12,
              child: RBtn('⏭', bg: kBg, fg: kTxt, border: kLine, onTap: h.skipToNext),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(child: StatCell('シャッフル', h.S.shuffle, h.toggleShuffle)),
            const SizedBox(width: 6),
            Expanded(child: StatCell('ノーマライズ', h.S.norm, h.toggleNorm)),
            const SizedBox(width: 6),
            Expanded(child: StatCell('スペアナ', h.S.viz, h.toggleViz)),
            const SizedBox(width: 6),
            Expanded(child: StatCell('全リスト', h.allMode, h.toggleAll)),
          ],
        ),
        if (h.S.norm) _normRef(),
      ],
    );
  }

  // ノーマライズがどの曲に合わせているか。押すと小さい順の一覧
  Widget _normRef() {
    final pl = h.normPl;
    final q = h.quietest(pl);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _showQuiet(pl),
      child: Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Row(
          children: [
            const Text('音量の基準: ', style: kMutS),
            Expanded(
              child: Text(q.isEmpty ? '未測定' : q.first.key.t,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: kCyan, fontFamily: kMono, fontSize: 12)),
            ),
            const Text(' ▶', style: kMutS),
          ],
        ),
      ),
    );
  }

  Future<void> _showQuiet(PList pl) {
    final q = h.quietest(pl);
    final rest = pl.items.length - q.length;
    return showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: kBg,
        shape: const RoundedRectangleBorder(side: BorderSide(color: kLine, width: 1.2)),
        title: Text('${pl.name}: 音の小さい曲', style: kTitle),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (q.isEmpty) const Text('まだ測定できた曲がありません', style: kMutS),
              for (var i = 0; i < q.length && i < 10; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                      i == 0
                          ? '1. ${q[i].key.t}\n   ← 今の基準'
                          : '${i + 1}. ${q[i].key.t}\n   これが基準なら全体が +${(q[i].value - q.first.value).toStringAsFixed(1)}dB',
                      style: TextStyle(
                          color: i == 0 ? kCyan : kTxt, fontFamily: kMono, fontSize: 13)),
                ),
              if (rest > 0) Text('音量が端末に記録されていない $rest 曲は除く', style: kMutS),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('閉じる', style: TextStyle(color: kMut, fontFamily: kMono)),
          ),
        ],
      ),
    );
  }

  Widget _tabs(PList cur) {
    return SizedBox(
      height: 48,
      child: Row(
        children: [
          Expanded(
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: RBtn(
                    ((h.playPl == kAllId && h.isPlaying) ? '♪' : '') + '全リスト/',
                    plain: true,
                    bevel: cur.id == kAllId,
                    bg: kBg,
                    fg: kDirBlue,
                    pad: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                    onTap: () {
                      _sel.clear();
                      h.selectPl(kAllId);
                    },
                  ),
                ),
                for (final p in h.S.pls)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: RBtn(
                      ((h.playPl == p.id && h.isPlaying) ? '♪' : '') + (p.offline ? '↓' : '') + p.name + '/',
                      plain: true,
                      bevel: p.id == cur.id,
                      bg: kBg,
                      fg: kDirBlue,
                      pad: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                      onTap: () {
                        _sel.clear();
                        h.selectPl(p.id);
                      },
                    ),
                  ),
                RBtn('[+]', plain: true, bg: kBg, fg: kGreen, onTap: _newPl),
              ],
            ),
          ),
          const SizedBox(width: 6),
          RBtn('menu', bg: kBg, fg: kGreen, onTap: _menuPl),
        ],
      ),
    );
  }

  // 全リストの種類の絞り込み（複数選べる）と、そのまま再生するボタン
  Widget _kindBar() {
    final counts = h.kindCounts();
    if (counts.isEmpty) return const SizedBox.shrink();
    final on = h.activeKinds;
    Widget chip(String label, bool sel, VoidCallback f) => Padding(
          padding: const EdgeInsets.only(right: 6),
          child: RBtn(label,
              bg: kBg,
              fg: sel ? kGreen : kMut,
              border: sel ? kGreen : kLine,
              fontSize: 13,
              pad: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              onTap: () {
                _sel.clear();
                f();
              }),
        );
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: SizedBox(
        height: 40,
        child: Row(
          children: [
            RBtn('▶再生',
                bg: kBg,
                fg: kCyan,
                border: kCyan,
                fontSize: 13,
                pad: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                onTap: h.startViewed),
            const SizedBox(width: 8),
            Expanded(
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  chip('全部', on.isEmpty, () => h.toggleKind(null)),
                  for (final e in kKindNames.entries)
                    if (counts.containsKey(e.key))
                      chip('${e.value}:${counts[e.key]}', on.contains(e.key), () => h.toggleKind(e.key)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _list(PList pl) {
    return Dbl(
      pad: const EdgeInsets.fromLTRB(8, 6, 4, 4),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Text('chako@home:~\$ ls ${pl.name}/',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: kPromptS),
              ),
              if (pl.offline && h.off.status.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Text(h.off.status,
                      style: const TextStyle(color: kCyan, fontSize: 12, fontFamily: kMono)),
                ),
              Text('${pl.items.length}曲', style: kMutS),
            ],
          ),
          const SizedBox(height: 4),
          Expanded(
            child: pl.items.isEmpty
                ? const Center(
                    child: Text('「追加」で曲を選んでください', style: kMutS),
                  )
                : ListView.builder(
                    controller: _sc,
                    itemExtent: kRow,
                    itemCount: pl.items.length,
                    itemBuilder: (context, i) {
                      final nowKey =
                          (h.playPl == kAllId || pl.id == kAllId) ? h.nowItem?.dupKeys.first : null;
                      final it = pl.items[i];
                      final now = (h.playPl == pl.id && h.playU == it.u) ||
                          (nowKey != null && it.dupKeys.first == nowKey);
                      final tile = InkWell(
                        onTap: () => _selMode
                            ? setState(() => _sel.contains(it.u) ? _sel.remove(it.u) : _sel.add(it.u))
                            : h.playFromList(pl.id, it.u),
                        onLongPress: () => setState(() => _sel.add(it.u)),
                        child: Container(
                          color: _sel.contains(it.u)
                              ? const Color(0xFF3A3A00)
                              : (now ? const Color(0xFF0A2A0A) : null),
                          child: Row(
                            children: [
                              SizedBox(
                                width: 34,
                                child: Text(_selMode ? (_sel.contains(it.u) ? '[x]' : '[ ]') : '${i + 1}',
                                    textAlign: TextAlign.right,
                                    style: _selMode && _sel.contains(it.u)
                                        ? const TextStyle(color: kGreen, fontSize: 13, fontFamily: kMono)
                                        : kMutS),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  (now ? '> ' : '') + (h.off.has(it) ? '↓ ' : '') + it.t,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: now ? kGreen : kTxt,
                                    fontSize: 16,
                                    letterSpacing: 0.8,
                                    fontWeight: now ? FontWeight.bold : FontWeight.normal,
                                    fontFamily: kMono,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                            ],
                          ),
                        ),
                      );
                      // 左へスワイプで消す（選択中は無効）。確認後に一覧から消えるので、いったん元に戻す
                      return Dismissible(
                        key: ValueKey('${pl.id}/${it.u}'),
                        direction: _selMode ? DismissDirection.none : DismissDirection.endToStart,
                        background: Container(
                          color: const Color(0xFF4A0000),
                          alignment: Alignment.centerRight,
                          padding: const EdgeInsets.only(right: 16),
                          child: const Text('消す', style: TextStyle(color: kRed, fontFamily: kMono, fontWeight: FontWeight.bold)),
                        ),
                        confirmDismiss: (_) async {
                          h.delItem(pl.id, it.u);
                          toast('消しました: ${it.t}');
                          return false;
                        },
                        child: tile,
                      );
                    },
                  ),
          ),
          if (_selMode) _selBar(pl),
        ],
      ),
    );
  }

  // 複数選択のときの操作バー
  Widget _selBar(PList pl) {
    final ids = pl.items.map((x) => x.u).toSet();
    _sel.removeWhere((u) => !ids.contains(u)); // 消えた曲は選択から外す
    return Container(
      padding: const EdgeInsets.only(top: 6),
      decoration: const BoxDecoration(border: Border(top: BorderSide(color: kLine))),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('${_sel.length}曲を選択中', style: kMutS),
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                child: RBtn(_sel.length == ids.length ? '全解除' : '全選択',
                    bg: kBg, fg: kTxt, border: kLine, fontSize: 13,
                    pad: const EdgeInsets.symmetric(horizontal: 4, vertical: 9),
                    onTap: () => setState(() {
                          if (_sel.length == ids.length) {
                            _sel.clear();
                          } else {
                            _sel.addAll(ids);
                          }
                        })),
              ),
              const SizedBox(width: 4),
              if (pl.id != kAllId) ...[
                Expanded(child: RBtn('移動', fontSize: 13, pad: const EdgeInsets.symmetric(horizontal: 4, vertical: 9), onTap: () => _selMove(pl, false))),
                const SizedBox(width: 4),
              ],
              Expanded(child: RBtn('コピー', fontSize: 13, pad: const EdgeInsets.symmetric(horizontal: 4, vertical: 9), onTap: () => _selMove(pl, true))),
              const SizedBox(width: 4),
              Expanded(
                child: RBtn('消す…', bg: kBg, fg: kRed, border: kRed, fontSize: 13,
                    pad: const EdgeInsets.symmetric(horizontal: 4, vertical: 9),
                    onTap: () => _selDeleteMenu(pl)),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: RBtn('やめる', bg: kBg, fg: kMut, border: kLine, fontSize: 13,
                    pad: const EdgeInsets.symmetric(horizontal: 4, vertical: 9),
                    onTap: () => setState(_sel.clear)),
              ),
            ],
          ),
          const SizedBox(height: 4),
        ],
      ),
    );
  }

  Future<void> _selDeleteMenu(PList pl) async {
    final a = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        backgroundColor: kBg,
        shape: const RoundedRectangleBorder(side: BorderSide(color: kLine, width: 1)),
        titlePadding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
        contentPadding: const EdgeInsets.only(bottom: 8),
        title: Text('# ${_sel.length}曲を選択中', style: kTitle),
        children: [
          MenuRow('選んだ曲を消す', () => Navigator.pop(c, 'del'), fg: kRed),
          if (pl.id != kAllId) MenuRow('選んだ曲以外を消す', () => Navigator.pop(c, 'keep'), fg: kRed),
          MenuRow('閉じる', () => Navigator.pop(c, 'x'), fg: kMut),
        ],
      ),
    );
    if (!mounted) return;
    if (a == 'del') {
      await _selDelete(pl);
    } else if (a == 'keep') {
      await _selKeepOnly(pl);
    }
  }

  Future<bool> _confirm(String msg) async {
    final r = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: kBg,
        shape: const RoundedRectangleBorder(side: BorderSide(color: kLine, width: 1.2)),
        content: Text(msg, style: const TextStyle(color: kTxt, fontFamily: kMono, fontSize: 14)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('やめる', style: TextStyle(color: kMut, fontFamily: kMono))),
          TextButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('実行', style: TextStyle(color: kRed, fontFamily: kMono))),
        ],
      ),
    );
    return r == true;
  }

  Future<void> _selKeepOnly(PList pl) async {
    final us = Set<String>.from(_sel);
    final n = pl.items.where((x) => !us.contains(x.u)).length;
    if (n == 0) {
      toast('消す曲がありません');
      return;
    }
    if (!await _confirm('選んだ${us.length}曲を残して、他の$n曲を「${pl.name}」から消します（曲のファイルは消えません）')) return;
    final d = await h.removeMany(pl.id, us, keepOnly: true);
    if (!mounted) return;
    setState(_sel.clear);
    toast('$d曲を消して、${us.length}曲を残しました');
  }

  Future<void> _selDelete(PList pl) async {
    final us = Set<String>.from(_sel);
    if (!await _confirm(pl.id == kAllId
        ? '選んだ${us.length}曲を、すべてのリストから消します'
        : '選んだ${us.length}曲を「${pl.name}」から消します')) return;
    final d = await h.removeMany(pl.id, us);
    if (!mounted) return;
    setState(_sel.clear);
    toast('$d曲を消しました');
  }

  Future<void> _selMove(PList pl, bool copy) async {
    final others = h.S.pls.where((p) => p.id != pl.id).toList();
    if (others.isEmpty) {
      toast('移動先のリストがありません（＋で新しいリストを作ってください）');
      return;
    }
    Widget mi(BuildContext c, String label, String key) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
          child: RBtn(label, fg: Colors.black, onTap: () => Navigator.pop(c, key)),
        );
    final dest = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        backgroundColor: kBg,
        shape: const RoundedRectangleBorder(side: BorderSide(color: kLine, width: 1.2)),
        title: Text(copy ? '# コピー先のリスト' : '# 移動先のリスト', style: kTitle),
        children: [
          for (final p in others) mi(c, p.name, p.id),
          mi(c, '閉じる', 'x'),
        ],
      ),
    );
    if (!mounted || dest == null || dest == 'x') return;
    final us = Set<String>.from(_sel);
    await h.moveMany(pl.id, us, dest, copy: copy);
    if (!mounted) return;
    setState(_sel.clear);
  }
}

// ------------------------------------------------------------ ファイル選択
class BrowserPage extends StatefulWidget {
  const BrowserPage({super.key, required this.h});
  final MusicHandler h;
  @override
  State<BrowserPage> createState() => _BrowserPageState();
}

class _BrowserPageState extends State<BrowserPage> {
  String dir = '';
  String? parent;
  List<Map<String, dynamic>> ents = [];
  String? err;
  bool loading = true;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    _load(widget.h.S.dir);
  }

  Future<void> _load(String d) async {
    setState(() {
      loading = true;
      err = null;
    });
    try {
      final j = await widget.h.api.ls(d);
      if (!mounted) return;
      setState(() {
        dir = (j['d'] ?? '').toString();
        parent = j['parent']?.toString();
        ents = [
          for (final e in (j['entries'] as List)) (e as Map).cast<String, dynamic>()
        ];
        loading = false;
      });
      widget.h.S.dir = dir;
      widget.h.saveSoon();
    } catch (e) {
      if (d.isNotEmpty) {
        await _load('');
        return;
      }
      if (!mounted) return;
      setState(() {
        err = '開けません: $e';
        loading = false;
      });
    }
  }

  Future<void> _add(String kind, String rel) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      List<Item> items;
      if (kind == 'audio') {
        // サーバーに聞いて「同じ曲」の目印（ファイル名＋サイズ）も付けてもらう
        try {
          items = await widget.h.api.tracks(rel);
        } catch (_) {
          items = [Item(u: _uid(), p: rel, t: _stem(rel))];
        }
      } else {
        toast('読み込み中…');
        items = await widget.h.api.tracks(rel);
      }
      if (items.isEmpty) {
        toast('曲が見つかりません');
      } else {
        widget.h.addItems(items);
      }
    } catch (e) {
      toast('追加できません: $e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: kBg,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
          child: Column(
            children: [
              Row(
                children: [
                  RBtn('‹ 上へ',
                      bevel: true,
                      onTap: parent == null ? null : () => _load(parent!)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('/$dir',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: kCyan, fontSize: 14, fontFamily: kMono)),
                  ),
                  const SizedBox(width: 8),
                  RBtn('閉じる', bevel: true, onTap: () => Navigator.pop(context)),
                ],
              ),
              const SizedBox(height: 8),
              Expanded(
                child: Dbl(
                  pad: const EdgeInsets.fromLTRB(6, 6, 2, 4),
                  child: loading
                      ? const Center(child: Text('読み込み中…', style: kMutS))
                      : err != null
                          ? Center(
                              child: Text(err!,
                                  style: const TextStyle(color: kRed, fontFamily: kMono)))
                          : ents.isEmpty
                              ? const Center(
                                  child: Text('（曲もフォルダもありません）', style: kMutS))
                              : ListView.builder(
                                  itemCount: ents.length,
                                  itemExtent: kRow,
                                  itemBuilder: (context, i) => _row(ents[i]),
                                ),
                ),
              ),
              const SizedBox(height: 8),
              RBtn('この階層の曲を全部追加',
                  bg: const Color(0xFF00A8A8),
                  onTap: busy ? null : () => _add('dir', dir)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _row(Map<String, dynamic> e) {
    final k = (e['k'] ?? '').toString();
    final n = (e['n'] ?? '').toString();
    final rel = dir.isEmpty ? n : '$dir/$n';
    final tag = k == 'dir' ? '[DIR]' : (k == 'arc' ? '[ARC]' : '[♪]');
    final col = k == 'dir' ? kCyan : (k == 'arc' ? kYellow : kTxt);
    return InkWell(
      onTap: () {
        if (k == 'dir') {
          _load(rel);
        } else {
          _add(k, rel);
        }
      },
      child: Row(
        children: [
          Text(tag, style: TextStyle(color: col, fontSize: 13, fontFamily: kMono)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(n,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: col, fontSize: 15, fontFamily: kMono)),
          ),
          InkWell(
            onTap: busy ? null : () => _add(k, rel),
            child: const SizedBox(
              width: 48,
              height: kRow,
              child: Center(
                child: Text('＋',
                    style: TextStyle(
                        color: kGreen, fontSize: 22, fontWeight: FontWeight.bold)),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ===== ここから: スペアナ＋鍵盤 (patch_viz_app.py が追加) =====
// 音と表示がずれるときの調整 (ミリ秒)。表示が遅れて見えるなら + に、先走るなら - にする
const int kVizOffsetMs = 0;

class VizData {
  final int nb;
  final int nk;
  final int keyLo;
  final double fps;
  final int n;
  final vz_td.Uint8List _b;
  VizData._(this.nb, this.nk, this.keyLo, this.fps, this.n, this._b);

  static VizData? parse(vz_td.Uint8List d) {
    if (d.length < 13 || d[0] != 0x56 || d[1] != 0x5A || d[2] != 0x30 || d[3] != 0x31) {
      return null;
    }
    final bd = vz_td.ByteData.sublistView(d);
    final nb = d[4];
    final nk = d[5];
    final lo = d[6];
    final fps = bd.getUint16(7, vz_td.Endian.little) / 100.0;
    final n = bd.getUint32(9, vz_td.Endian.little);
    if (nb == 0 || nk == 0 || fps <= 0 || d.length < 13 + n * (nb + nk)) return null;
    return VizData._(nb, nk, lo, fps, n, d);
  }

  int band(int f, int i) => _b[13 + f * (nb + nk) + i];
  int key(int f, int k) => _b[13 + f * (nb + nk) + nb + k];
}

class VizPanel extends StatefulWidget {
  final MusicHandler h;
  final Item? item;
  const VizPanel({Key? key, required this.h, required this.item}) : super(key: key);

  @override
  State<VizPanel> createState() => _VizPanelState();
}

class _VizPanelState extends State<VizPanel> {
  static final Map<String, VizData> _cache = <String, VizData>{};
  late final LowFps _ac;
  StreamSubscription<bool>? _sub;
  VizData? _data;
  String _status = '';
  int _seq = 0;
  int _last = 0;
  List<double> _bars = List<double>.filled(32, 0.0);
  List<double> _peaks = List<double>.filled(32, 0.0);
  List<double> _keys = List<double>.filled(61, 0.0);
  int _keyLo = 36;

  @override
  void initState() {
    super.initState();
    _ac = LowFps(() {
      if (mounted) setState(() {});
    });
    _sub = widget.h.player.playingStream.listen((_) => _sync());
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void didUpdateWidget(VizPanel old) {
    super.didUpdateWidget(old);
    if (old.item?.key != widget.item?.key) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _load());
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    _ac.dispose();
    super.dispose();
  }

  void _clear() {
    for (var i = 0; i < _bars.length; i++) {
      _bars[i] = 0.0;
      _peaks[i] = 0.0;
    }
    for (var i = 0; i < _keys.length; i++) {
      _keys[i] = 0.0;
    }
  }

  void _sync() {
    if (!mounted) return;
    if (_data != null && widget.h.player.playing) {
      if (!_ac.isRunning) _ac.start();
    } else {
      if (_ac.isRunning) _ac.stop();
      _clear();
      setState(() {});
    }
  }

  void _setData(VizData d) {
    setState(() {
      _data = d;
      _status = '';
      if (_bars.length != d.nb) {
        _bars = List<double>.filled(d.nb, 0.0);
        _peaks = List<double>.filled(d.nb, 0.0);
      }
      if (_keys.length != d.nk) _keys = List<double>.filled(d.nk, 0.0);
      _keyLo = d.keyLo;
    });
    _sync();
  }

  Future<void> _load() async {
    if (!mounted) return;
    final it = widget.item;
    final my = ++_seq;
    if (_ac.isRunning) _ac.stop();
    _clear();
    if (it == null) {
      setState(() {
        _data = null;
        _status = 'NO DATA';
      });
      return;
    }
    final c = _cache[it.key];
    if (c != null) {
      _setData(c);
      return;
    }
    setState(() {
      _data = null;
      _status = 'ANALYZING...';
    });
    if (!await VizStore.has(it)) {
      await Future.delayed(const Duration(milliseconds: 1500));
      if (!mounted || my != _seq) return;
    }
    final d = await VizStore.get(widget.h, it, cancellable: true);
    if (!mounted || my != _seq) return;
    if (d == null) {
      setState(() => _status = 'NO SIGNAL');
      return;
    }
    if (_cache.length >= 4) _cache.remove(_cache.keys.first);
    _cache[it.key] = d;
    _setData(d);
  }

  // 1フレーム分、表示の値を進める (上がるときは即、下がるときはゆっくり)
  void _step() {
    final now = DateTime.now().microsecondsSinceEpoch;
    double dt = _last == 0 ? 0.016 : (now - _last) / 1000000.0;
    if (dt > 0.1) dt = 0.1;
    _last = now;
    final d = _data;
    int f = -1;
    if (d != null && widget.h.player.playing) {
      f = ((widget.h.player.position.inMilliseconds + kVizOffsetMs) * d.fps / 1000.0).floor();
      if (f < 0 || f >= d.n) f = -1;
    }
    for (var i = 0; i < _bars.length; i++) {
      final double t = (f >= 0 && d != null && i < d.nb) ? d.band(f, i) / 255.0 : 0.0;
      _bars[i] = t >= _bars[i] ? t : max(t, _bars[i] - dt * 2.5);
      _peaks[i] = _bars[i] >= _peaks[i] ? _bars[i] : max(_bars[i], _peaks[i] - dt * 0.4);
    }
    for (var k = 0; k < _keys.length; k++) {
      final double t = (f >= 0 && d != null && k < d.nk) ? d.key(f, k).toDouble() : 0.0;
      _keys[k] = t >= _keys[k] ? t : max(t, _keys[k] - dt * 8.0);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 4),
      child: Builder(
        builder: (context) {
          _step();
          return Stack(
            children: [
          Column(
            children: [
              SizedBox(
                height: 64,
                width: double.infinity,
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: CustomPaint(painter: _VzSpecPainter(_bars, _peaks)),
                    ),
                    if (_status.isNotEmpty) Center(child: Text(_status, style: kMutS)),
                  ],
                ),
              ),
              const SizedBox(height: 3),
              SizedBox(
                height: 30,
                width: double.infinity,
                child: CustomPaint(painter: _VzKeyPainter(_keys, _keyLo)),
              ),
              SizedBox(
                height: 12,
                width: double.infinity,
                child: CustomPaint(painter: _VzLabelPainter(_keyLo, _keys.length)),
              ),
            ],
          ),
          Positioned.fill(
            child: IgnorePointer(child: CustomPaint(painter: _VzScanPainter())),
          ),
            ],
          );
        },
      ),
    );
  }
}

// スペアナ: ドットの積み木風。下から緑 → 黄 → 赤。白い点はピークホールド
class _VzSpecPainter extends CustomPainter {
  final List<double> v;
  final List<double> pk;
  _VzSpecPainter(this.v, this.pk);

  @override
  void paint(Canvas canvas, Size s) {
    final n = v.length ~/ 2;
    if (n == 0) return;
    const double gap = 3.0;
    const double segH = 6.0;
    const double segGap = 2.0;
    final bw = (s.width - gap * (n - 1)) / n;
    final segs = (s.height / (segH + segGap)).floor();
    final p = Paint();
    for (var i = 0; i < n; i++) {
      final x = i * (bw + gap);
      final lit = (max(v[2 * i], v[2 * i + 1]) * segs).round();
      final pks = (max(pk[2 * i], pk[2 * i + 1]) * segs).round() - 1;
      for (var j = 0; j < segs; j++) {
        final y = s.height - (j + 1) * (segH + segGap) + segGap;
        final t = j / segs;
        if (j < lit) {
          p.color = t < 0.6
              ? const Color(0xFF55FF55)
              : (t < 0.85 ? const Color(0xFFFFFF55) : const Color(0xFFFF5555));
        } else if (j == pks && j > 0) {
          p.color = const Color(0xFFFFFFFF);
        } else {
          p.color = const Color(0xFF1E1E1E);
        }
        canvas.drawRect(Rect.fromLTWH(x, y, bw, segH), p);
      }
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}

// 鍵盤: 鳴っている音の鍵が光る。強さで 水色 → 黄色 → ピンク
class _VzKeyPainter extends CustomPainter {
  final List<double> kd;
  final int lo;
  _VzKeyPainter(this.kd, this.lo);

  static const List<int> _wi = [0, 0, 1, 1, 2, 3, 3, 4, 4, 5, 5, 6];
  static const List<bool> _bk = [
    false, true, false, true, false, false, true, false, true, false, true, false
  ];
  static const List<Color> _wc = [
    Color(0xFFE6E6E6),
    Color(0xFF55FFFF),
    Color(0xFFFFFF55),
    Color(0xFFFF55FF),
  ];
  static const List<Color> _kc = [
    Color(0xFF111111),
    Color(0xFF00AAAA),
    Color(0xFFAAAA00),
    Color(0xFFAA00AA),
  ];

  static int _idx(int m) => ((m - 36) ~/ 12) * 7 + _wi[m % 12];

  int _lv(double x) {
    if (x < 0.15) return 0;
    final c = x.ceil();
    return c < 1 ? 1 : (c > 3 ? 3 : c);
  }

  @override
  void paint(Canvas canvas, Size s) {
    final nk = kd.length;
    if (nk == 0) return;
    final base = _idx(lo);
    final whites = _idx(lo + nk - 1) - base + 1;
    final wk = s.width / whites;
    final p = Paint();
    for (var k = 0; k < nk; k++) {
      final m = lo + k;
      if (_bk[m % 12]) continue;
      final x = (_idx(m) - base) * wk;
      p.color = _wc[_lv(kd[k])];
      canvas.drawRect(Rect.fromLTWH(x, 0, wk - 1, s.height), p);
    }
    final bw = wk * 0.62;
    for (var k = 0; k < nk; k++) {
      final m = lo + k;
      if (!_bk[m % 12]) continue;
      final cx = (_idx(m) - base + 1) * wk;
      p.color = _kc[_lv(kd[k])];
      canvas.drawRect(Rect.fromLTWH(cx - bw / 2, 0, bw, s.height * 0.62), p);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}

// 解析データの保存 (スマホ内)。サーバーに繋がらなくても表示できるようにする
class VizStore {
  static Directory? _dir;

  static Future<Directory?> _d() async {
    if (_dir != null) return _dir;
    try {
      final base = await getApplicationDocumentsDirectory();
      final d = Directory('${base.path}/music_viz');
      if (!await d.exists()) await d.create(recursive: true);
      _dir = d;
    } catch (_) {}
    return _dir;
  }

  static Future<File?> _file(Item it) async {
    final d = await _d();
    return d == null ? null : File('${d.path}/${it.key}.bin');
  }

  static Future<bool> has(Item it) async {
    final f = await _file(it);
    return f != null && await f.exists();
  }

  static Future<void> _save(Item it, vz_td.Uint8List b) async {
    final f = await _file(it);
    if (f == null) return;
    try {
      final tmp = File('${f.path}.part');
      await tmp.writeAsBytes(b, flush: true);
      await tmp.rename(f.path);
      await _prune(f.parent);
    } catch (_) {}
  }

  // 古いものから消して、200曲分までにする
  static Future<void> _prune(Directory d) async {
    try {
      final fs = <File>[];
      await for (final e in d.list()) {
        if (e is File && e.path.endsWith('.bin')) fs.add(e);
      }
      if (fs.length <= 200) return;
      fs.sort((a, b) => a.statSync().modified.compareTo(b.statSync().modified));
      for (var i = 0; i < fs.length - 200; i++) {
        await fs[i].delete();
      }
    } catch (_) {}
  }

  // スマホにあればそれを、なければサーバーで解析してもらって保存する
  static Future<VizData?> get(MusicHandler h, Item it,
      {bool cancellable = false}) async {
    try {
      final f = await _file(it);
      if (f != null && await f.exists()) {
        final cd = VizData.parse(await f.readAsBytes());
        if (cd != null) return cd;
      }
      vz_td.Uint8List? b;
      if (it.isPhone) {
        final path = h.off.localPath(it) ??
            await Pmd.ensureWav(h.off.phoneDir, it.p.substring(6),
                cancellable: cancellable);
        if (path == null) return null;
        b = await h.api.uploadViz(File(path), path.split('.').last);
      } else {
        final r = await h.api.c
            .get(h.api.fileUri(it).replace(path: '/music/api/viz'))
            .timeout(const Duration(seconds: 180));
        if (r.statusCode == 200) b = r.bodyBytes;
      }
      if (b == null) return null;
      final d = VizData.parse(b);
      if (d == null) return null;
      await _save(it, b);
      return d;
    } catch (_) {
      return null;
    }
  }

  // スマホに保存済みの曲 (とスマホ内ファイル) の解析データを、先に集めておく
  static Future<void> prefetchAll(MusicHandler h) async {
    final its = <Item>[];
    final seen = <String>{};
    for (final pl in h.S.pls) {
      for (final it in pl.items) {
        if (seen.add(it.key) && h.off.has(it)) its.add(it);
      }
    }
    const msg = '解析データを保存中';
    var shown = false;
    for (final it in its) {
      if (await has(it)) continue;
      if (!shown) {
        shown = true;
        h.off.status = msg;
        h.notifyUi();
      }
      final d = await get(h, it);
      if (d == null) break; // サーバーに繋がらない等は次回に回す
    }
    if (shown && h.off.status == msg) {
      h.off.status = '';
      h.notifyUi();
    }
  }
}

extension VizApi on Api {
  // スマホ内の曲をサーバーに一度だけ送って、解析データを受け取る (サーバーには残らない)
  Future<vz_td.Uint8List?> uploadViz(File f, String ext) async {
    try {
      final len = await f.length();
      if (len > 150 * 1024 * 1024) return null;
      final req = http.StreamedRequest('POST', _u('viz_upload', {'x': ext}));
      req.contentLength = len;
      req.headers['Content-Type'] = 'application/octet-stream';
      f.openRead().listen(req.sink.add,
          onDone: req.sink.close, onError: (_) => req.sink.close());
      final res = await c.send(req).timeout(const Duration(minutes: 5));
      final bytes = await res.stream.toBytes();
      if (res.statusCode != 200) return null;
      return bytes;
    } catch (_) {
      return null;
    }
  }
}
// スキャンライン: ブラウン管っぽい薄い横線
class _VzScanPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size s) {
    final p = Paint()..color = const Color(0x50000000);
    for (double y = 1; y < s.height; y += 3) {
      canvas.drawRect(Rect.fromLTWH(0, y, s.width, 1), p);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

// 鍵盤の下の音名 (C の位置に C2〜C7)
class _VzLabelPainter extends CustomPainter {
  final int lo;
  final int nk;
  _VzLabelPainter(this.lo, this.nk);

  @override
  void paint(Canvas canvas, Size s) {
    if (nk == 0) return;
    final base = _VzKeyPainter._idx(lo);
    final whites = _VzKeyPainter._idx(lo + nk - 1) - base + 1;
    final wk = s.width / whites;
    for (var m = lo; m < lo + nk; m++) {
      if (m % 12 != 0) continue;
      final tp = TextPainter(
        text: TextSpan(
          text: 'C${m ~/ 12 - 1}',
          style: TextStyle(color: const Color(0xFF8A8A8A), fontSize: 9, fontFamily: kMono),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset((_VzKeyPainter._idx(m) - base) * wk, 1));
    }
  }

  @override
  bool shouldRepaint(covariant _VzLabelPainter old) => old.lo != lo || old.nk != nk;
}

// ===== ここまで =====
