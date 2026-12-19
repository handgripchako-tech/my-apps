import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

const channel = MethodChannel('chako/filer');
// 自宅サーバー（Tailscale の IP）。最初からこの宛先で繋がる
const defaultServer = 'http://100.102.7.80:5000';

/// 設定（端末に覚えておく）
/// 挿してある USBメモリ・SDカード
class Volume {
  final String name;
  final String path;
  final int total;
  final int free;
  const Volume(this.name, this.path, this.total, this.free);
}

class Cfg {
  static List<Volume> volumes = [];

  static Future<void> loadVolumes() async {
    try {
      final l = await channel.invokeMethod('volumes');
      if (l is! List) return;
      volumes = [
        for (final m in l)
          Volume('${(m as Map)['name']}', '${m['path']}', (m['total'] as num?)?.toInt() ?? 0, (m['free'] as num?)?.toInt() ?? 0)
      ];
    } catch (_) {}
  }

  /// そのパスがある場所（本体か USB など）のいちばん上
  static String rootOf(String p) {
    if (p == root || p.startsWith('$root/')) return root;
    final m = RegExp(r'^/storage/(?!emulated(?:/|$))[^/]+').firstMatch(p);
    return m?.group(0) ?? root;
  }

  static String rootName(String r) {
    if (r == root) return 'メイン';
    for (final v in volumes) {
      if (v.path == r) return v.name;
    }
    return 'USB';
  }

  static String server = defaultServer;
  static bool showHidden = false;
  static bool preview = true; // 画像・動画のプレビュー欄
  static String start = 'home'; // 起動時に開く画面: home / server
  static String root = '/storage/emulated/0';
  static String subHost = ''; // サブ機の Tailscale の IP
  static String subKey = ''; // サブ機の画面に出る合言葉

  static Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    server = p.getString('server') ?? defaultServer;
    showHidden = p.getBool('hidden') ?? false;
    preview = p.getBool('preview') ?? true;
    start = p.getString('start') ?? 'home';
    subHost = p.getString('subHost') ?? '';
    subKey = p.getString('subKey') ?? '';
    try {
      final r = await channel.invokeMethod('root');
      if (r is String && r.isNotEmpty) root = r;
    } catch (_) {}
  }

  static Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('server', server);
    await p.setBool('hidden', showHidden);
    await p.setBool('preview', preview);
    await p.setString('start', start);
    await p.setString('subHost', subHost);
    await p.setString('subKey', subKey);
  }
}

class FsError implements Exception {
  final String msg;
  final int code; // 通信先が返した番号（分からなければ 0）
  final bool net; // 通信が切れた（もう一度やれば続きから進める）
  FsError(this.msg, [this.code = 0, this.net = false]);
  @override
  String toString() => msg;
}

class FEntry {
  final String name;
  final String path;
  final bool isDir;
  final int size;
  final int mtime; // ミリ秒
  const FEntry(this.name, this.path, this.isDir, this.size, this.mtime);
}

class Crumb {
  final String label;
  final String path;
  const Crumb(this.label, this.path);
}

// ---------- 名前・サイズ・日付の小道具 ----------
String fmtSize(int n) {
  if (n < 1024) return '$n B';
  final k = n / 1024;
  if (k < 1024) return '${k.toStringAsFixed(k < 10 ? 1 : 0)} KB';
  final m = k / 1024;
  if (m < 1024) return '${m.toStringAsFixed(m < 10 ? 1 : 0)} MB';
  final g = m / 1024;
  return '${g.toStringAsFixed(g < 10 ? 2 : 1)} GB';
}

String _two(int n) => n.toString().padLeft(2, '0');

String fmtDate(int ms) {
  if (ms <= 0) return '';
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${d.year}-${_two(d.month)}-${_two(d.day)} ${_two(d.hour)}:${_two(d.minute)}';
}

String extOf(String name) {
  final i = name.lastIndexOf('.');
  if (i <= 0 || i == name.length - 1) return '';
  return name.substring(i + 1).toLowerCase();
}

const _imgExt = {'jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp', 'heic', 'heif'};
const _audExt = {'mp3', 'm4a', 'aac', 'wav', 'flac', 'ogg', 'opus', 'wma', 'mid', 'midi', 'amr'};
const _vidExt = {'mp4', 'mkv', 'avi', 'mov', 'webm', '3gp', 'ts', 'm4v', 'wmv', 'flv'};
const _docExt = {'pdf', 'txt', 'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'csv', 'md', 'rtf', 'epub', 'odt'};
const _apkExt = {'apk', 'xapk', 'apks'};
const _txtExt = {
  'txt', 'log', 'md', 'json', 'xml', 'csv', 'ini', 'conf', 'cfg', 'yml', 'yaml', 'py', 'sh', 'dart',
  'kt', 'java', 'js', 'html', 'css', 'bat', 'toml', 'properties', 'gradle'
};
const _zipExt = {'zip', '7z', 'rar', 'tar', 'gz', 'tgz', 'bz2', 'xz', 'lzh'};

/// image / audio / video / doc / apk / zip / other
String kindOf(String name) {
  final e = extOf(name);
  if (_imgExt.contains(e)) return 'image';
  if (_audExt.contains(e)) return 'audio';
  if (_vidExt.contains(e)) return 'video';
  if (_apkExt.contains(e)) return 'apk';
  if (_zipExt.contains(e)) return 'zip';
  if (_docExt.contains(e)) return 'doc';
  return 'other';
}

bool isDocExt(String name) => _docExt.contains(extOf(name));
bool isTextName(String name) => _txtExt.contains(extOf(name));

String mimeOf(String name) {
  switch (extOf(name)) {
    case 'jpg':
    case 'jpeg':
      return 'image/jpeg';
    case 'png':
      return 'image/png';
    case 'gif':
      return 'image/gif';
    case 'webp':
      return 'image/webp';
    case 'mp3':
      return 'audio/mpeg';
    case 'm4a':
    case 'aac':
      return 'audio/mp4';
    case 'wav':
      return 'audio/wav';
    case 'flac':
      return 'audio/flac';
    case 'ogg':
    case 'opus':
      return 'audio/ogg';
    case 'mp4':
    case 'm4v':
      return 'video/mp4';
    case 'mkv':
      return 'video/x-matroska';
    case 'webm':
      return 'video/webm';
    case 'avi':
      return 'video/x-msvideo';
    case 'pdf':
      return 'application/pdf';
    case 'apk':
      return 'application/vnd.android.package-archive';
    case 'zip':
      return 'application/zip';
    case 'txt':
    case 'log':
    case 'md':
    case 'csv':
      return 'text/plain';
    case 'html':
      return 'text/html';
    case 'json':
      return 'application/json';
  }
  return '*/*';
}

// ---------- 場所（端末 / サーバー）の共通の形 ----------
abstract class Fs {
  bool get isDisk => false; // PC-98 ディスクイメージの中
  bool get isServer; // 通信ごしの場所（サーバー・サブ機）
  String get id; // L=この端末 S=サーバー B=サブ機
  String get label;
  String get deleteNote;
  String deleteNoteFor(String path) => deleteNote;
  Future<List<FEntry>> list(String path);
  Future<void> mkdir(String path);
  Future<String> rename(String path, String newName);
  Future<void> delete(List<String> paths);
  Future<void> copyOne(String from, String to);
  Future<void> moveOne(String from, String to);
  List<Crumb> crumbs(String path);

  String join(String dir, String name) => dir.endsWith('/') ? '$dir$name' : '$dir/$name';
  String basename(String p) => p.substring(p.lastIndexOf('/') + 1);
  String parent(String p) {
    final i = p.lastIndexOf('/');
    return i <= 0 ? '/' : p.substring(0, i);
  }
}

class LocalFs extends Fs {
  @override
  bool get isServer => false;
  @override
  String get id => 'L';
  @override
  String get label => '端末';
  @override
  String get deleteNote => '元に戻せません。';

  @override
  Future<List<FEntry>> list(String path) async {
    final out = <FEntry>[];
    for (final e in Directory(path).listSync(followLinks: false)) {
      try {
        final st = e.statSync();
        final dir = st.type == FileSystemEntityType.directory;
        out.add(FEntry(basename(e.path), e.path, dir, dir ? 0 : st.size, st.modified.millisecondsSinceEpoch));
      } catch (_) {}
    }
    return out;
  }

  @override
  Future<void> mkdir(String path) async {
    if (FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.notFound) {
      throw FsError('同じ名前がすでにあります');
    }
    Directory(path).createSync();
  }

  @override
  Future<String> rename(String path, String newName) async {
    final to = join(parent(path), newName);
    if (FileSystemEntity.typeSync(to, followLinks: false) != FileSystemEntityType.notFound) {
      throw FsError('同じ名前がすでにあります');
    }
    if (FileSystemEntity.isDirectorySync(path)) {
      Directory(path).renameSync(to);
    } else {
      File(path).renameSync(to);
    }
    return to;
  }

  @override
  Future<void> delete(List<String> paths) async {
    for (final p in paths) {
      final t = FileSystemEntity.typeSync(p, followLinks: false);
      if (t == FileSystemEntityType.directory) {
        Directory(p).deleteSync(recursive: true);
      } else if (t == FileSystemEntityType.link) {
        Link(p).deleteSync();
      } else if (t == FileSystemEntityType.file) {
        File(p).deleteSync();
      }
    }
  }

  // 大きいファイルでも画面が固まらないように、非同期でコピーする
  Future<void> _copyRec(String from, String to) async {
    final t = FileSystemEntity.typeSync(from, followLinks: false);
    if (t == FileSystemEntityType.directory) {
      Directory(to).createSync();
      for (final e in Directory(from).listSync(followLinks: false)) {
        await _copyRec(e.path, join(to, basename(e.path)));
      }
    } else if (t == FileSystemEntityType.file) {
      final existed = File(to).existsSync();
      try {
        await File(from).copy(to);
      } on FileSystemException {
        // 空き不足や抜いたときに、書きかけを残さない
        if (!existed) {
          try {
            File(to).deleteSync();
          } catch (_) {}
        }
        rethrow;
      }
    }
  }

  @override
  Future<void> copyOne(String from, String to) => _copyRec(from, to);

  @override
  Future<void> moveOne(String from, String to) async {
    try {
      if (FileSystemEntity.isDirectorySync(from)) {
        Directory(from).renameSync(to);
      } else {
        File(from).renameSync(to);
      }
    } on FileSystemException {
      // 別のドライブなどで名前の付け替えができないときは、コピーして消す
      await _copyRec(from, to);
      await delete([from]);
    }
  }

  @override
  List<Crumb> crumbs(String path) {
    final root = Cfg.rootOf(path);
    final c = <Crumb>[Crumb(Cfg.rootName(root), root)];
    if (path.startsWith(root) && path.length > root.length) {
      var acc = root;
      for (final s in path.substring(root.length).split('/')) {
        if (s.isEmpty) continue;
        acc = '$acc/$s';
        c.add(Crumb(s, acc));
      }
    }
    return c;
  }
}

class SrvRoot {
  final String name;
  final String path;
  final int total;
  final int free;
  const SrvRoot(this.name, this.path, this.total, this.free);
}

const gdriveName = 'Googleドライブ';

class ServerFs extends Fs {
  List<SrvRoot> roots = [];

  /// サーバーがつないでいる Googleドライブ（なければ null）
  SrvRoot? get gdrive {
    for (final r in roots) {
      if (r.name == gdriveName) return r;
    }
    return null;
  }

  /// パスが入っている場所（いちばん深いもの）
  SrvRoot? rootFor(String path) {
    SrvRoot? best;
    for (final r in roots) {
      if (path == r.path || path.startsWith('${r.path}/')) {
        if (best == null || r.path.length > best.path.length) best = r;
      }
    }
    return best;
  }

  @override
  String deleteNoteFor(String path) =>
      rootFor(path)?.name == gdriveName ? 'Googleドライブのゴミ箱へ移します。' : deleteNote;

  @override
  bool get isServer => true;
  @override
  String get id => 'S';
  @override
  String get label => 'サーバー';
  String get base => Cfg.server;
  Map<String, String> get headers => const {};
  String get offline => 'サーバーに繋がりません（Tailscaleがオンか確認してください）';
  @override
  String get deleteNote => 'サーバーのゴミ箱（~/.fm_trash）へ移します。';

  Uri _u(String p, [Map<String, String>? q]) => Uri.parse(base).replace(path: p, queryParameters: q);

  String urlFor(String path) => _u('/fm/download', {'path': path}).toString();

  Future<T> _wrap<T>(Future<T> Function() f) async {
    try {
      return await f();
    } on TimeoutException {
      throw FsError(offline, 0, true);
    } on SocketException {
      throw FsError(offline, 0, true);
    } on HttpException {
      throw FsError(offline, 0, true);
    } on http.ClientException {
      throw FsError(offline, 0, true);
    }
  }

  Map<String, dynamic> _parse(http.Response r) {
    Map<String, dynamic> j = {};
    try {
      final d = jsonDecode(utf8.decode(r.bodyBytes));
      if (d is Map<String, dynamic>) j = d;
    } catch (_) {}
    if (r.statusCode != 200) {
      throw FsError('${j['error'] ?? 'サーバーのエラー (${r.statusCode})'}', r.statusCode);
    }
    return j;
  }

  int get waitSec => 12;
  int get rootsSec => 6;

  Future<Map<String, dynamic>> _get(String p, [Map<String, String>? q, int? sec]) => _wrap(() async {
        final r = await http.get(_u(p, q), headers: headers).timeout(Duration(seconds: sec ?? waitSec));
        return _parse(r);
      });

  Future<Map<String, dynamic>> _post(String p, Map<String, dynamic> body, [int sec = 600]) => _wrap(() async {
        final r = await http
            .post(_u(p), headers: {...headers, 'content-type': 'application/json'}, body: jsonEncode(body))
            .timeout(Duration(seconds: sec));
        return _parse(r);
      });

  /// 場所の一覧（ホーム・NAS と空き容量）を読み直す
  Future<List<SrvRoot>> loadRoots() async {
    final j = await _get('/fm/roots', null, rootsSec);
    final l = <SrvRoot>[];
    for (final r in (j['roots'] as List? ?? [])) {
      final m = r as Map;
      l.add(SrvRoot('${m['name']}', '${m['path']}', (m['total'] as num?)?.toInt() ?? 0, (m['free'] as num?)?.toInt() ?? 0));
    }
    roots = l;
    return l;
  }

  @override
  Future<List<FEntry>> list(String path) async {
    if (path.isEmpty) {
      final rs = await loadRoots();
      return [for (final r in rs) FEntry(r.name, r.path, true, 0, 0)];
    }
    final j = await _get('/fm/list', {'path': path});
    final out = <FEntry>[];
    for (final e in (j['entries'] as List? ?? [])) {
      final m = e as Map;
      final n = '${m['n']}';
      out.add(FEntry(n, join(path, n), m['d'] == true, (m['s'] as num?)?.toInt() ?? 0, (m['m'] as num?)?.toInt() ?? 0));
    }
    return out;
  }

  @override
  Future<void> mkdir(String path) async {
    await _post('/fm/mkdir', {'path': path});
  }

  @override
  Future<String> rename(String path, String newName) async {
    final j = await _post('/fm/rename', {'path': path, 'name': newName});
    return '${j['path'] ?? join(parent(path), newName)}';
  }

  @override
  Future<void> delete(List<String> paths) async {
    await _post('/fm/delete', {'paths': paths});
  }

  // ---- 解凍（サーバーで行う） ----
  Future<String> extractStart(String src, String password) async =>
      '${(await _post('/fm/extract', {'src': src, 'password': password}, 30))['id']}';

  Future<Map<String, dynamic>> extractStatus(String id) => _get('/fm/extract', {'id': id});

  Future<void> extractCancel(String id) async {
    await _post('/fm/extract_cancel', {'id': id}, 15);
  }

  Future<void> emptyTrash() async {
    await _post('/fm/empty_trash', {});
  }

  @override
  Future<void> copyOne(String from, String to) async {
    await _post('/fm/copy', {'src': from, 'dst': to});
  }

  @override
  Future<void> moveOne(String from, String to) async {
    await _post('/fm/move', {'src': from, 'dst': to});
  }

  @override
  String parent(String p) {
    for (final r in roots) {
      if (r.path == p) return '';
    }
    final i = p.lastIndexOf('/');
    return i <= 0 ? '' : p.substring(0, i);
  }

  @override
  List<Crumb> crumbs(String path) {
    final c = <Crumb>[Crumb(label, '')];
    if (path.isEmpty) return c;
    final r = rootFor(path);
    if (r != null) {
      c.add(Crumb(r.name, r.path));
      var acc = r.path;
      for (final s in path.substring(r.path.length).split('/')) {
        if (s.isEmpty) continue;
        acc = '$acc/$s';
        c.add(Crumb(s, acc));
      }
    }
    return c;
  }

  // ---- 横断検索・サムネイル・圧縮 ----
  /// 名前と種類で探す。place は 'server'（ホーム・NAS）か 'gdrive'
  Future<(List<FEntry>, bool)> search(String q, String kind, String place) async {
    final j = await _get('/fm/search', {'q': q, 'kind': kind, 'place': place}, 40);
    final out = <FEntry>[];
    for (final e in (j['entries'] as List? ?? [])) {
      final m = e as Map;
      final p = '${m['p']}';
      out.add(FEntry(basename(p), p, m['d'] == true, (m['s'] as num?)?.toInt() ?? 0, (m['m'] as num?)?.toInt() ?? 0));
    }
    return (out, j['more'] == true);
  }

  String thumbUrl(FEntry e) => _u('/fm/thumb', {'path': e.path, 'v': '${e.mtime}'}).toString();

  Future<String> zipStart(List<String> paths, String dst) async =>
      '${(await _post('/fm/compress', {'paths': paths, 'dst': dst}, 30))['id']}';

  Future<Map<String, dynamic>> zipStatus(String id) => _get('/fm/compress', {'id': id});

  Future<void> zipCancel(String id) async {
    await _post('/fm/compress_cancel', {'id': id}, 15);
  }

  // ---- 送る・受け取る（tag があれば、切れても続きから） ----
  /// 送りかけの大きさ。続きから送れない相手（古いもの・ドライブ）は null
  Future<int?> _partSize(String destPath, String tag) async {
    try {
      final j = await _get('/fm/part', {'path': destPath, 'tag': tag});
      return (j['size'] as num?)?.toInt() ?? 0;
    } on FsError catch (e) {
      if (e.code == 404 || e.code == 405) return null;
      rethrow;
    }
  }

  Future<void> dropPart(String destPath, String tag) async {
    try {
      await _post('/fm/part_drop', {'path': destPath, 'tag': tag}, 15);
    } catch (_) {} // 消せなくても隠しファイルが残るだけ
  }

  /// 端末のファイルをサーバーへ置く
  Future<void> upload(String localPath, String destPath,
      {String? tag, void Function(int sent, int want)? onBytes, bool Function()? cancelled}) async {
    final f = File(localPath);
    final len = f.lengthSync();
    final have = tag == null ? null : await _partSize(destPath, tag);
    final from = have != null && have <= len ? have : 0;
    var sent = from;
    try {
      await _put(
          destPath,
          len - from,
          f.openRead(from).map((b) {
            if (cancelled != null && cancelled()) throw FsError('中止しました');
            sent += b.length;
            onBytes?.call(sent, len);
            return b;
          }),
          have == null ? const {} : {'tag': tag!, 'offset': '$from'});
    } catch (_) {
      if (cancelled != null && cancelled()) {
        if (have != null) await dropPart(destPath, tag!);
        return;
      }
      rethrow;
    }
  }

  Future<void> _put(String destPath, int len, Stream<List<int>> data, [Map<String, String> extra = const {}]) =>
      _wrap(() async {
        final req = http.StreamedRequest('PUT', _u('/fm/upload', {'path': destPath, ...extra}));
        req.contentLength = len;
        req.headers.addAll(headers);
        final fut = req.send();
        // 送り先が先に断ることがあるので、送り終わりは待たずに返事を待つ
        Object? broke;
        unawaited(req.sink.addStream(data).catchError((Object e) {
          broke = e;
        }).whenComplete(() => req.sink.close()));
        final resp = await fut;
        final body = await resp.stream.bytesToString();
        if (broke != null) throw FsError('途中で切れました', 0, true);
        if (resp.statusCode != 200) {
          String m = 'アップロードに失敗 (${resp.statusCode})';
          try {
            final d = jsonDecode(body);
            if (d is Map && d['error'] != null) m = '${d['error']}';
          } catch (_) {}
          throw FsError(m, resp.statusCode, m.startsWith('途中'));
        }
      });

  /// 短い文章をファイルとして置く
  Future<void> writeText(String destPath, String text) async {
    final b = utf8.encode(text);
    await _put(destPath, b.length, Stream<List<int>>.value(b));
  }

  /// サーバーに、サブ機と直接やり取りしてもらう（この端末は指示と見守りだけ）。
  /// pull はサブ機→サーバー、push はサーバー→サブ機。
  /// 直接できない（サーバーが古い・サブ機に届かない）ときは false
  Future<bool> direct(String mode, String srcPath, String destPath, String tag, bool Function() cancelled,
      void Function(int bytes, int total) onBytes) async {
    String id;
    try {
      final j = await _post('/fm/direct',
          {'mode': mode, 'host': Cfg.subHost, 'key': Cfg.subKey, 'src': srcPath, 'dst': destPath, 'tag': tag}, 40);
      id = '${j['id']}';
    } on FsError catch (e) {
      if (e.code == 404 || e.code == 405 || e.code == 502) return false;
      rethrow;
    }
    var lost = 0;
    var told = false;
    while (true) {
      await Future<void>.delayed(const Duration(milliseconds: 700));
      Map<String, dynamic> s;
      try {
        if (cancelled() && !told) {
          await _post('/fm/direct_cancel', {'id': id}, 15);
          told = true;
        }
        s = await _get('/fm/direct', {'id': id});
        lost = 0;
      } on FsError catch (e) {
        // 一瞬切れただけなら待つ
        if (e.code != 0 || ++lost >= 10) rethrow;
        continue;
      }
      onBytes((s['bytes'] as num?)?.toInt() ?? 0, (s['total'] as num?)?.toInt() ?? 0);
      if (s['done'] != true) continue;
      final err = '${s['error'] ?? ''}';
      if (err.isNotEmpty) throw FsError(err, 0, s['retry'] == true);
      return true;
    }
  }

  /// こちらのファイルを、受け取りながら別の通信先（dst）へ送る
  Future<void> relayTo(String srcPath, ServerFs dst, String destPath, {void Function(int got, int want)? onBytes}) async {
    final client = http.Client();
    try {
      final get = http.Request('GET', _u('/fm/download', {'path': srcPath}));
      get.headers.addAll(headers);
      final from = await _wrap(() => client.send(get));
      if (from.statusCode != 200) {
        throw FsError('ダウンロードに失敗 (${from.statusCode})');
      }
      final want = from.contentLength;
      if (want == null) throw FsError('大きさが分からないので送れません');
      var got = 0;
      await dst._put(
          destPath,
          want,
          from.stream.map((b) {
            got += b.length;
            onBytes?.call(got, want);
            return b;
          }));
      // 途中で切れたものを成功にしない（移動だと元を消すため）
      if (got != want) throw FsError('途中で切れました。もう一度試してください', 0, true);
    } finally {
      client.close();
    }
  }

  /// サーバーのファイルを端末へ落とす。
  /// onBytes は受け取った量と全体（不明なら null）、cancelled が true になると中止する。
  /// tag があれば、切れたときに途中のものを残して、次は続きから受け取る
  Future<void> download(String srcPath, String localPath,
          {String? tag, void Function(int got, int? total)? onBytes, bool Function()? cancelled}) =>
      _wrap(() async {
        final client = http.Client();
        final stop = Completer<void>();
        // 通信が止まっていても中止できるように、別に見張る
        final watch = Timer.periodic(const Duration(milliseconds: 200), (_) {
          if (cancelled != null && cancelled() && !stop.isCompleted) stop.completeError(FsError('中止しました'));
        });
        final dir = localPath.substring(0, localPath.lastIndexOf('/'));
        final part = File(tag == null ? localPath : '$dir/.fm_$tag.fmpart');
        StreamSubscription<List<int>>? sub;
        IOSink? sink;
        var ok = false;
        var keep = false;
        try {
          var have = tag != null && part.existsSync() ? part.lengthSync() : 0;
          final req = http.Request('GET', _u('/fm/download', {'path': srcPath}));
          req.headers.addAll(headers);
          if (have > 0) req.headers['range'] = 'bytes=$have-';
          final resp = await Future.any<http.StreamedResponse>(
              [client.send(req), stop.future.then<http.StreamedResponse>((_) => throw FsError('中止しました'))]);
          if (resp.statusCode == 416) {
            // 大きさが合わない送りかけは捨てる
            part.deleteSync();
            throw FsError('途中から続けられませんでした', 416, true);
          }
          if (resp.statusCode != 200 && resp.statusCode != 206) {
            keep = tag != null;
            throw FsError('ダウンロードに失敗 (${resp.statusCode})', resp.statusCode);
          }
          if (resp.statusCode == 200) have = 0; // 続きに対応していない相手
          final want = resp.contentLength == null ? null : have + resp.contentLength!;
          final out = part.openWrite(mode: have > 0 ? FileMode.append : FileMode.write);
          sink = out;
          keep = tag != null;
          var got = have;
          final body = resp.stream.map((b) {
            got += b.length;
            onBytes?.call(got, want);
            return b;
          });
          final end = Completer<void>();
          sub = body.listen(out.add, onError: end.completeError, onDone: end.complete, cancelOnError: true);
          await Future.any<void>([end.future, stop.future]);
          await out.close();
          sink = null;
          // 途中で切れたものを成功にしない（移動だと元を消すため）
          if (want != null && part.lengthSync() != want) {
            throw FsError('途中で切れました。もう一度試してください', 0, true);
          }
          if (tag != null) part.renameSync(localPath);
          ok = true;
        } finally {
          watch.cancel();
          await sub?.cancel();
          client.close();
          try {
            await sink?.close();
            if (cancelled != null && cancelled()) keep = false;
            if (!ok && !keep && part.existsSync()) part.deleteSync();
          } catch (_) {}
        }
      });
}

/// 共有をオンにしたサブ機。通信の形はサーバーと同じで、合言葉を付ける
class ShareFs extends ServerFs {
  @override
  String get id => 'B';
  @override
  String get label => 'サブ機';
  @override
  String get base => 'http://${Cfg.subHost}:5077';
  @override
  int get waitSec => 30;
  @override
  int get rootsSec => 30;
  @override
  Map<String, String> get headers => {'x-fm-key': Cfg.subKey};
  @override
  String get offline => 'サブ機に繋がりません（サブ機の共有と、両方のTailscaleを確認してください）';
  @override
  String get deleteNote => 'サブ機から完全に消します。元に戻せません。';
}

/// 共有の ServerFs（ホームの接続確認と画面で同じものを使う）
final ServerFs serverFs = ServerFs();
final ShareFs subFs = ShareFs();
final LocalFs localFs = LocalFs();
