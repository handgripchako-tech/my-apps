// PC-98 のディスクイメージ（hdi / fdi / d88 など）を、フォルダのように扱う場所。
// ファイラーのタブで開いて、コピー・貼り付けでそのまま取り出せる。
import 'dart:io';
import 'dart:typed_data';

import '../fs.dart' hide Volume;
import 'disk.dart';

/// ディスクイメージとして開ける拡張子（まぎれのないもの）
const diskExts = {'hdi', 'fdi', 'd88', '88d', 'd98', '98d', 'd68', 'nfd', 'nhd', 'hdm', 'xdf', 'dup', 'tfd', 'fdd'};

/// 「ディスクとして開く」で選べば開ける拡張子（ほかの用途とまぎれやすいもの）
const diskExtsMaybe = {'dsk', 'img', 'hdd'};

bool isDiskName(String name) => diskExts.contains(extOf(name));
bool maybeDiskName(String name) => diskExtsMaybe.contains(extOf(name));

class _Res {
  final Fat? fat; // null は複数パーティションの一番上（パーティションの一覧）
  final int cluster; // 開いているフォルダのクラスタ（0 はルート）
  final DirEntry? entry; // 指しているファイル・フォルダ（ルートなら null）
  const _Res(this.fat, this.cluster, this.entry);
}

/// ディスクイメージの中身
class DiskFs extends Fs {
  DiskFs._(this.disk, this.vols, this.srcPath, this.title, this.editable, this._serial) {
    final used = <String>{};
    for (var i = 0; i < vols.length; i++) {
      var n = vols[i].name.replaceAll('/', '_').trim();
      if (n.isEmpty) n = 'パーティション${i + 1}';
      var k = 2;
      var u = n;
      while (!used.add(u)) {
        u = '$n ($k)';
        k++;
      }
      _volNames.add(u);
    }
  }

  static int _next = 1;
  // 同じイメージを二重に開かない（編集がぶつからないように）
  static final Map<String, DiskFs> _open = <String, DiskFs>{};

  final Disk disk;
  final List<Volume> vols;
  final String srcPath; // 元のイメージの場所（保存の書き戻し先）
  final String title;
  final bool editable;
  final int _serial;
  final List<String> _volNames = <String>[];

  static DiskFs? opened(String srcPath) => _open[srcPath];

  /// path のイメージを開く。editable は、書き戻してよいか（サーバー上のものは false）
  static Future<DiskFs> open(String path, {required String title, bool editable = true}) async {
    final have = _open[path];
    if (have != null) return have;
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final Disk d;
    try {
      d = openDisk(path);
    } on FormatException catch (e) {
      throw FsError(e.message);
    }
    try {
      final v = findVolumes(d);
      if (v.isEmpty) {
        throw FsError('中身（FAT のボリューム）が見つかりませんでした');
      }
      final fs = DiskFs._(d, v, path, title, editable && d.writable, _next++);
      _open[path] = fs;
      return fs;
    } catch (_) {
      d.close();
      rethrow;
    }
  }

  /// タブを閉じるときなど。メモリを返す
  void release() {
    if (_open[srcPath] == this) _open.remove(srcPath);
    disk.close();
  }

  bool get modified => disk.modified;

  @override
  bool get isDisk => true;
  @override
  bool get isServer => false;
  @override
  String get id => 'D$_serial';
  @override
  String get label => title;
  @override
  String get deleteNote => editable
      ? 'ディスクの中から消します。「ディスクを保存」するまで、元のイメージは変わりません。'
      : '';

  String get baseName {
    final i = title.lastIndexOf('.');
    return i > 0 ? title.substring(0, i) : title;
  }

  // ---------- 場所の読み解き ----------
  List<String> _segs(String path) => [for (final s in path.split('/')) if (s.isNotEmpty) s];

  _Res _resolve(String path) {
    var segs = _segs(path);
    final Fat fat;
    if (vols.length > 1) {
      if (segs.isEmpty) return const _Res(null, 0, null);
      final i = _volNames.indexOf(segs.first);
      if (i < 0) throw FsError('見つかりません: ${segs.first}');
      fat = vols[i].fat;
      segs = segs.sublist(1);
    } else {
      fat = vols.first.fat;
    }
    var cluster = 0;
    DirEntry? entry;
    for (var n = 0; n < segs.length; n++) {
      final want = segs[n].toUpperCase();
      DirEntry? hit;
      for (final e in fat.list(cluster)) {
        if (e.name.toUpperCase() == want) {
          hit = e;
          break;
        }
      }
      if (hit == null) throw FsError('見つかりません: ${segs[n]}');
      if (!hit.isDir && n < segs.length - 1) throw FsError('フォルダではありません: ${segs[n]}');
      entry = hit;
      if (hit.isDir) cluster = hit.cluster;
    }
    return _Res(fat, cluster, entry);
  }

  // ---------- 読む ----------
  @override
  Future<List<FEntry>> list(String path) async {
    final r = _resolve(path);
    if (r.fat == null) {
      return [for (final n in _volNames) FEntry(n, join(path, n), true, 0, 0)];
    }
    final out = <FEntry>[];
    for (final e in r.fat!.list(r.cluster)) {
      out.add(FEntry(e.name, join(path, e.name), e.isDir, e.isDir ? 0 : e.size, e.time?.millisecondsSinceEpoch ?? 0));
    }
    return out;
  }

  /// ファイルの中身
  Uint8List readFile(String path) {
    final r = _resolve(path);
    final e = r.entry;
    if (r.fat == null || e == null || e.isDir) throw FsError('ファイルではありません');
    return r.fat!.readFile(e);
  }

  @override
  List<Crumb> crumbs(String path) {
    final c = <Crumb>[Crumb(title, '/')];
    var acc = '';
    for (final s in _segs(path)) {
      acc = '$acc/$s';
      c.add(Crumb(s, acc));
    }
    return c;
  }

  /// ディスクの情報（メニューの「ディスクの情報」）
  String info() {
    final b = StringBuffer()
      ..writeln('形式: ${disk.format}')
      ..writeln('構成: ${disk.geometry}')
      ..writeln('場所: $srcPath');
    for (var i = 0; i < vols.length; i++) {
      final f = vols[i].fat;
      b.writeln('');
      if (vols.length > 1) b.writeln('【${_volNames[i]}】');
      b.writeln('FAT${f.bits} / ${fmtSize(f.totalBytes)} / 空き ${fmtSize(f.freeClusters() * f.clusterBytes)}');
      if (f.label.isNotEmpty) b.writeln('ラベル: ${f.label}');
      final head = f.list(0).take(3).map((e) => '${e.name}(cl ${e.cluster})').join(' ');
      if (head.isNotEmpty) b.writeln('ルート先頭: $head');
    }
    if (!editable) b.writeln('\n取り出し専用（編集できない種類か、サーバー上のイメージです）');
    return b.toString().trimRight();
  }

  // ---------- 書く ----------
  void _need() {
    if (!editable) throw FsError('このディスクは取り出し専用です（編集できない種類か、サーバー上のイメージです）');
  }

  T _guard<T>(T Function() body) {
    try {
      final v = body();
      disk.modified = true;
      return v;
    } on FormatException catch (e) {
      throw FsError(e.message);
    }
  }

  _Res _parentOf(String path) {
    final r = _resolve(parent(path));
    if (r.fat == null) throw FsError('パーティションの中に置いてください');
    return r;
  }

  @override
  Future<void> mkdir(String path) async {
    _need();
    final p = _parentOf(path);
    final name = basename(path);
    _guard(() => p.fat!.mkdir(p.cluster, name));
  }

  @override
  Future<String> rename(String path, String newName) async {
    _need();
    final r = _resolve(path);
    final e = r.entry;
    if (r.fat == null || e == null) throw FsError('名前は変えられません');
    _guard(() => r.fat!.rename(e, newName));
    // 実際についた名前（大文字にそろう）を探す
    final dir = parent(path);
    final made = r.fat!.list(e.parent).where((x) => x.entryOff == e.entryOff);
    return join(dir, made.isEmpty ? newName : made.first.name);
  }

  @override
  Future<void> delete(List<String> paths) async {
    _need();
    for (final p in paths) {
      final r = _resolve(p);
      final e = r.entry;
      if (r.fat == null || e == null) throw FsError('消せません: $p');
      _guard(() => r.fat!.delete(e));
    }
  }

  /// ファイルを置く（8.3 形式の名前でなければ断る）
  Future<void> putFile(String to, Uint8List data) async {
    _need();
    final p = _parentOf(to);
    final name = basename(to);
    _guard(() => p.fat!.addFile(p.cluster, name, data));
  }

  Future<void> _copyRec(String from, String to) async {
    final r = _resolve(from);
    final e = r.entry;
    if (r.fat == null || e == null) throw FsError('コピーできません: $from');
    if (e.isDir) {
      await mkdir(to);
      for (final k in await list(from)) {
        await _copyRec(k.path, join(to, k.name));
      }
    } else {
      await putFile(to, r.fat!.readFile(e));
    }
  }

  @override
  Future<void> copyOne(String from, String to) async {
    _need();
    await _copyRec(from, to);
  }

  @override
  Future<void> moveOne(String from, String to) async {
    _need();
    final r = _resolve(from);
    final e = r.entry;
    if (r.fat == null || e == null) throw FsError('移せません: $from');
    final d = _parentOf(to);
    if (!identical(d.fat, r.fat)) {
      // 別のパーティションへは、コピーして消す
      await _copyRec(from, to);
      await delete([from]);
      return;
    }
    _guard(() => r.fat!.move(e, d.cluster));
    final want = basename(to);
    if (want.toUpperCase() != e.name.toUpperCase()) {
      final moved = d.fat!.list(d.cluster).where((x) => x.name.toUpperCase() == e.name.toUpperCase());
      if (moved.isNotEmpty) _guard(() => d.fat!.rename(moved.first, want));
    }
  }

  /// パーティション（ボリューム）の名前の一覧
  List<String> get volumeNames => List<String>.unmodifiable(_volNames);

  /// システムの入ったディスクイメージ [srcImage] から、起動セクタと IO.SYS・MSDOS.SYS・COMMAND.COM を
  /// このディスクのボリューム [vol] へ移す。戻り値は移したものの説明。
  Future<String> installSystem(String srcImage, {int vol = 0}) async {
    _need();
    if (vol < 0 || vol >= vols.length) throw FsError('移し先のパーティションが選べません');
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final Disk other;
    try {
      other = openDisk(srcImage);
    } on FormatException catch (e) {
      throw FsError('元のディスクを開けません: ${e.message}');
    }
    try {
      Fat? from;
      for (final v in findVolumes(other)) {
        final have = {for (final e in v.fat.list(0)) if (!e.isDir) e.name.toUpperCase()};
        if (Fat.systemNames.every(have.contains)) {
          from = v.fat;
          break;
        }
      }
      if (from == null) {
        throw FsError('元のディスクに IO.SYS・MSDOS.SYS・COMMAND.COM がそろっていません');
      }
      final f = from;
      return _guard(() => vols[vol].fat.installSystem(f));
    } finally {
      other.close();
    }
  }

  /// 編集を元のイメージのファイルへ書き戻す
  Future<void> save() async {
    _need();
    final img = disk.image;
    if (img == null) throw FsError('保存できない種類のイメージです');
    final tmp = File('$srcPath.fmtmp');
    try {
      await tmp.writeAsBytes(img, flush: true);
      await tmp.rename(srcPath);
    } catch (e) {
      try {
        if (tmp.existsSync()) tmp.deleteSync();
      } catch (_) {}
      throw FsError('保存できませんでした: $e');
    }
    disk.modified = false;
  }
}
