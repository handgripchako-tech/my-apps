import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'extract.dart';
import 'fs.dart';
import 'hot.dart';
import 'jobs.dart';
import 'launch.dart';
import 'ops.dart';
import 'pc98/archive.dart' show openArchive;
import 'pc98/archive_page.dart' show ArchivePage;
import 'pc98/diskfs.dart';
import 'pc98/pmd_page.dart' show PmdPage;
import 'pc98/preview.dart' show PreviewPage;
import 'thumbs.dart';
import 'ui.dart';
import 'viewers.dart';

class _Ic {
  final String icon;
  final Color color;
  const _Ic(this.icon, this.color);
}

_Ic iconFor(FEntry e) {
  if (e.isDir) return const _Ic('folder', kYellow);
  if (isDiskName(e.name)) return const _Ic('sd_storage', kCyan);
  switch (kindOf(e.name)) {
    case 'image':
      return const _Ic('image', kMagenta);
    case 'audio':
      return const _Ic('music_note', kCyan);
    case 'video':
      return const _Ic('movie', kRed);
    case 'apk':
      return const _Ic('android', kGreen);
    case 'zip':
      return const _Ic('archive', kYellow);
    case 'doc':
      return const _Ic('description', kBlue);
  }
  if (isTextName(e.name)) return const _Ic('article', kTxt);
  return const _Ic('insert_drive_file', kMut);
}

String _msg(Object e) {
  if (e is FileSystemException) {
    final os = e.osError?.message ?? '';
    return '${e.message}${os.isNotEmpty ? '（$os）' : ''}';
  }
  return '$e';
}

/// フォルダ / 一覧を見る画面（端末・サーバー共通）
/// loader があるときは「画像」などの一覧（フォルダ移動なし）
class BrowserPage extends StatefulWidget {
  const BrowserPage({
    super.key,
    required this.fs,
    required this.title,
    this.startPath = '',
    this.rootPath = '',
    this.loader,
    this.grid = false,
    this.folders = false,
    this.embedded = false,
    this.active = true,
    this.pinned = false,
    this.onPin,
    this.onPath,
    this.onOpenDir,
    this.compact = false,
    this.mark,
    this.markSerial = 0,
    this.target,
    this.onOpenDisk,
  });
  final Fs fs;
  final String title;
  final String startPath;
  final String rootPath;
  final Future<List<FEntry>> Function()? loader;
  final bool grid;
  final bool folders; // 種類別の一覧を、フォルダごとにまとめて出せる
  final bool embedded; // タブの中に入れるとき true（上の余白はタブ側で取る）
  final bool active; // タブのうち今見ているもの（戻るボタンを受ける）
  final bool pinned;
  final VoidCallback? onPin;
  final void Function(String path)? onPath;
  final void Function(FEntry dir)? onOpenDir; // 検索結果のフォルダは別のタブで開く
  final bool compact; // 上下分割の片側（バーを低く、プレビューは出さない）
  final String? mark; // 開いたら色を付けて見せるもののパス
  final int markSerial; // 同じタブでもう一度見せるときに増える
  final SendTarget? Function()? target; // 分割の反対側のフォルダ
  final void Function(Fs fs, String title)? onOpenDisk; // ディスクイメージの中を新しいタブで開く
  @override
  State<BrowserPage> createState() => _BrowserPageState();
}

/// 「反対側へ送る」の行き先
class SendTarget {
  final Fs fs;
  final String dir;
  const SendTarget(this.fs, this.dir);
}

class _BrowserPageState extends State<BrowserPage> {
  late String _cur = widget.startPath;
  FEntry? _peek; // プレビュー欄に出しているもの
  List<FEntry> _all = <FEntry>[];
  bool _loading = true;
  String? _err;
  final Set<String> _sel = <String>{};
  String _sort = 'name';
  bool _asc = true;
  late bool _grid = widget.grid;
  late bool _group = widget.folders; // フォルダ別にするか
  String? _folder; // フォルダ別で開いているフォルダ
  String? _lastFolder; // 直前に開いていたフォルダ（一覧に戻ったときに色を付ける）
  String _query = '';
  bool _searching = false;
  bool _changed = false;
  final TextEditingController _qc = TextEditingController();
  final ScrollController _cc = ScrollController();
  final ScrollController _lc = ScrollController(); // 一覧
  final Set<String> _hit = <String>{}; // 貼り付けたばかりのもの（色を付ける）
  final Map<int, BuildContext> _ctx = <int, BuildContext>{};

  Fs get fs => widget.fs;
  bool get _flat => widget.loader != null;
  bool get _atRoot => _flat || _cur == widget.rootPath;

  @override
  void initState() {
    super.initState();
    if (_flat) {
      _sort = 'date';
      _asc = false;
    }
    Clip.tick.addListener(_onClip);
    Changes.tick.addListener(_onChange);
    _start();
  }

  Future<void> _start() async {
    final m = widget.mark;
    if (m != null) _hit.add(m);
    // サーバーは場所の一覧がないと、パンくずと「戻る」が正しく出ない
    final f = widget.fs;
    if (f is ServerFs && f.roots.isEmpty && widget.startPath.isNotEmpty) {
      try {
        await f.loadRoots();
      } catch (_) {}
    }
    await _load();
    if (m != null) await _reveal();
  }

  @override
  void didUpdateWidget(BrowserPage old) {
    super.didUpdateWidget(old);
    final m = widget.mark;
    if (m != null && widget.markSerial != old.markSerial) {
      // 画面を組み立てている途中なので、終わってから移動する
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _go(fs.parent(m));
        _hit
          ..clear()
          ..add(m);
        unawaited(_load().then((_) => _reveal()));
      });
    }
  }

  void _onClip() {
    if (mounted) setState(() {});
  }

  void _onChange() {
    if (!mounted || identical(Changes.source, this)) return;
    _load();
  }

  void _markChanged() {
    _changed = true;
    Changes.bump(this);
  }

  @override
  void dispose() {
    Clip.tick.removeListener(_onClip);
    Changes.tick.removeListener(_onChange);
    _qc.dispose();
    _cc.dispose();
    _lc.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _err = null;
    });
    try {
      final l = _flat ? await widget.loader!() : await fs.list(_cur);
      if (!mounted) return;
      setState(() {
        _all = l;
        _loading = false;
        _sel.removeWhere((p) => !l.any((e) => e.path == p));
        if (_peek != null && !l.any((e) => e.path == _peek!.path)) _peek = null;
        // 中身が全部なくなったら、フォルダの一覧に戻る
        if (_folder != null && !l.any((e) => fs.parent(e.path) == _folder)) _folder = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _err = _msg(e);
        _loading = false;
      });
    }
  }

  /// [to] が [from] より上の階層なら、[to] の中で [from] へ続くフォルダを返す
  String? _cameFrom(String from, String to) {
    var p = from;
    for (var i = 0; i < 100 && p != to; i++) {
      final up = fs.parent(p);
      if (up == p) return null;
      if (up == to) return p;
      p = up;
    }
    return null;
  }

  void _go(String path) {
    // 上の階層へ戻るときは、いま居たフォルダに色を付けて、そこまでスクロールする
    final back = _flat ? null : _cameFrom(_cur, path);
    setState(() {
      _cur = path;
      _peek = null;
      _sel.clear();
      _hit.clear();
      _query = '';
      _searching = false;
      _qc.clear();
      if (back != null) _hit.add(back);
    });
    widget.onPath?.call(path);
    unawaited(_load().then((_) => back != null && mounted && _cur == path ? _reveal() : null));
  }

  void _back() {
    if (_sel.isNotEmpty) {
      setState(_sel.clear);
      return;
    }
    if (_searching) {
      setState(() {
        _searching = false;
        _query = '';
        _qc.clear();
      });
      return;
    }
    if (_folder != null) {
      setState(() => _folder = null);
      return;
    }
    if (!_atRoot) {
      _go(fs.parent(_cur));
      return;
    }
    Navigator.pop(context, _changed);
  }

  List<FEntry> _visible() {
    Iterable<FEntry> l = _all.where((e) => Cfg.showHidden || !e.name.startsWith('.'));
    if (_query.isNotEmpty) {
      final q = _query.toLowerCase();
      l = l.where((e) => e.name.toLowerCase().contains(q));
    }
    if (_folder != null) l = l.where((e) => fs.parent(e.path) == _folder);
    final out = l.toList();
    out.sort((a, b) {
      if (!_flat && a.isDir != b.isDir) return a.isDir ? -1 : 1;
      int r;
      if (_sort == 'date') {
        r = a.mtime.compareTo(b.mtime);
      } else if (_sort == 'size') {
        r = a.size.compareTo(b.size);
      } else {
        r = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      }
      return _asc ? r : -r;
    });
    return out;
  }

  List<FEntry> _selected() => _all.where((e) => _sel.contains(e.path)).toList();

  void _toggle(FEntry e) {
    setState(() {
      if (!_sel.add(e.path)) _sel.remove(e.path);
    });
  }

  // ---------- 進み具合のダイアログ付きで処理する ----------
  Future<bool> _busy(String title, Future<void> Function(Progress p) job, {bool cancelable = false}) async {
    final p = Progress();
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => PopScope(
        canPop: false,
        child: pcDialog(
          ctx,
          title,
          ValueListenableBuilder<int>(
            valueListenable: p.tick,
            builder: (c, v, w) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(p.text.isEmpty ? '準備中…' : p.text,
                    maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kTxt, fontSize: 14)),
                const SizedBox(height: 10),
                BlockBar(p.total == 0 ? 0.0 : p.done / p.total, color: kCyan),
                const SizedBox(height: 6),
                Text(p.info.isNotEmpty ? p.info : (p.total == 0 ? '' : '${p.done} / ${p.total}'), style: const TextStyle(color: kMut, fontSize: 13)),
              ],
            ),
          ),
          [
            if (cancelable) PcBtn('中止', onTap: () => p.cancel = true) else const SizedBox(height: 44),
          ],
        ),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 30));
    String? err;
    try {
      await job(p);
    } catch (e) {
      err = _msg(e);
    }
    if (mounted) Navigator.of(context, rootNavigator: true).pop();
    // 自分で中止したときは失敗の表示を出さない
    if (err != null && !p.cancel && mounted) {
      await pcAlert(context, '失敗しました', err);
    }
    return err == null;
  }

  // ---------- 開く ----------
  Future<void> _tap(FEntry e, List<FEntry> shown) async {
    if (_sel.isNotEmpty) {
      _toggle(e);
      return;
    }
    if (e.isDir) {
      if (_flat) {
        widget.onOpenDir?.call(e);
      } else {
        _go(e.path);
      }
      return;
    }
    if (Launch.picking) {
      await _give([e]);
      return;
    }
    final here = fs;
    if (here is DiskFs) {
      await _openInDisk(here, e, shown);
      return;
    }
    if (isDiskName(e.name)) {
      await _openDisk(e);
      return;
    }
    final k = kindOf(e.name);
    // 画像・動画は、1回目でプレビュー欄に出し、2回目で開く
    if (Cfg.preview && !widget.compact && hasThumb(e) && !fs.isDisk && _peek?.path != e.path) {
      setState(() => _peek = e);
      return;
    }
    if (k == 'image') {
      final imgs = shown.where((x) => !x.isDir && kindOf(x.name) == 'image').toList();
      final i = imgs.indexWhere((x) => x.path == e.path);
      await Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => ImageViewerPage(fs: fs, items: imgs, index: i < 0 ? 0 : i)),
      );
      return;
    }
    if (isTextName(e.name) && e.size <= 2 * 1024 * 1024) {
      await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => TextViewerPage(fs: fs, entry: e)));
      return;
    }
    final f = fs;
    if (canExtract(e) && canExtractOn(f)) {
      final how = await pcPick<String>(context, '${e.name}（${fmtSize(e.size)}）', [
        const MapEntry('ここに解凍する', 'extract'),
        MapEntry(f.isServer ? '端末に落として、アプリで開く' : 'アプリで開く', 'open'),
      ]);
      if (how == null || !mounted) return;
      if (how == 'extract') {
        _extract([e]);
        return;
      }
      await _openExternal(e, confirmed: true);
      return;
    }
    if (f is ServerFs && f is! ShareFs && k == 'video' && await _stream(f, e)) return;
    await _openExternal(e);
  }

  /// ディスクイメージの中のファイルを開く（圧縮ファイルは中身の一覧、画像は表示、そのほかはテキスト/HEX）
  Future<void> _openInDisk(DiskFs d, FEntry e, List<FEntry> shown) async {
    try {
      if (kindOf(e.name) == 'image') {
        final imgs = shown.where((x) => !x.isDir && kindOf(x.name) == 'image').toList();
        final i = imgs.indexWhere((x) => x.path == e.path);
        await Navigator.push(
          context,
          MaterialPageRoute<void>(builder: (_) => ImageViewerPage(fs: d, items: imgs, index: i < 0 ? 0 : i)),
        );
        return;
      }
      final data = d.readFile(e.path);
      final arc = openArchive(data);
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
            builder: (_) => arc != null ? ArchivePage(name: e.name, bytes: data, arc: arc) : PreviewPage(name: e.name, bytes: data)),
      );
    } catch (err) {
      if (mounted) pcToast(context, '開けませんでした: ${_msg(err)}');
    }
  }

  /// ディスクイメージ（hdi・fdi など）を、フォルダのように新しいタブで開く
  Future<void> _openDisk(FEntry e) async {
    final f = fs;
    var path = e.path;
    var editable = true;
    if (f is ServerFs) {
      // サーバーのものは、端末に落としてから開く（編集はできない）
      if (e.size >= 100 * 1024 * 1024) {
        final ok = await pcConfirm(context, '大きなファイル', '${e.name}\n${fmtSize(e.size)} あります。端末に落としてから開きます。続けますか？', ok: '続ける');
        if (!ok || !mounted) return;
      }
      final tmp = '${Directory.systemTemp.path}/fm_open_disk_${DateTime.now().microsecondsSinceEpoch}_${e.name}';
      final got = await _busy('${f.label}から取得中', (p) async {
        p.text = e.name;
        p.update();
        await _fetch(f, p, e, tmp);
        if (p.cancel) throw FsError('中止しました');
      }, cancelable: true);
      if (!got || !mounted) return;
      path = tmp;
      editable = false;
    }
    DiskFs? opened;
    final ok = await _busy('ディスクを開いています', (p) async {
      p.text = e.name;
      p.update();
      opened = await DiskFs.open(path, title: e.name, editable: editable);
    });
    final d = opened;
    if (!ok || d == null || !mounted) return;
    final cb = widget.onOpenDisk;
    if (cb != null) {
      cb(d, e.name);
    } else {
      await Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => BrowserPage(fs: d, title: e.name, startPath: '/', rootPath: '/')),
      );
    }
  }

  Future<void> _saveDisk() async {
    final d = fs;
    if (d is! DiskFs) return;
    final ok = await _busy('ディスクを保存中', (p) async {
      p.text = d.title;
      p.update();
      await d.save();
    });
    if (ok && mounted) {
      pcToast(context, '保存しました: ${d.title}');
      _markChanged();
      setState(() {});
    }
  }

  /// コピーしておいたシステムディスクから、このディスクへ起動システムを移す
  Future<void> _diskSystem() async {
    final d = fs;
    if (d is! DiskFs) return;
    final clip = Clip.items;
    if (!Clip.has || clip.length != 1 || clip.first.isDir || !(isDiskName(clip.first.name) || maybeDiskName(clip.first.name))) {
      await pcAlert(context, 'システムを移す',
          '先に、システムの入ったディスク（hdi・fdi など）を一覧で選んで「コピー」してください。\nそのあと、移したいディスクのタブで、もう一度このメニューを選びます。');
      return;
    }
    var vol = 0;
    if (d.vols.length > 1) {
      final names = d.volumeNames;
      final pick = await pcPick<int>(context, '移し先のパーティション', [for (var i = 0; i < names.length; i++) MapEntry(names[i], i)]);
      if (pick == null || !mounted) return;
      vol = pick;
    }
    final from = clip.first;
    final src = Clip.fs!;
    final go = await pcConfirm(
        context,
        'システムを移す',
        '「${from.name}」の起動セクタと IO.SYS・MSDOS.SYS・COMMAND.COM を、「${d.title}」へ移します。\n'
        '同名のシステムファイルは置き換わり、ルートの先頭にあるファイルは後ろへ動きます。\n'
        '「ディスクを保存」するまで、元のイメージは変わりません。',
        ok: '移す');
    if (!go || !mounted) return;
    var path = from.path;
    if (src is DiskFs) {
      pcToast(context, 'ディスクの中のディスクは使えません');
      return;
    }
    if (src is ServerFs) {
      final tmp = '${Directory.systemTemp.path}/fm_open_sys_${DateTime.now().microsecondsSinceEpoch}_${from.name}';
      final got = await _busy('${src.label}から取得中', (p) async {
        p.text = from.name;
        p.update();
        await _fetch(src, p, from, tmp);
        if (p.cancel) throw FsError('中止しました');
      }, cancelable: true);
      if (!got || !mounted) return;
      path = tmp;
    }
    var msg = '';
    final ok = await _busy('システムを移しています', (p) async {
      p.text = from.name;
      p.update();
      msg = await d.installSystem(path, vol: vol);
    });
    if (!ok || !mounted) return;
    _markChanged();
    setState(() {});
    await _load();
    if (!mounted) return;
    await pcAlert(context, '移しました', '$msg\n\nまだ保存していません。メニューの「ディスクを保存」で書き込みます。');
  }

  Future<void> _diskInfo() async {
    final d = fs;
    if (d is DiskFs) await pcAlert(context, 'ディスクの情報', d.info());
  }

  void _diskPmd() {
    final d = fs;
    if (d is! DiskFs) return;
    Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => PmdPage(disk: d.disk, vols: d.vols, baseName: d.baseName)),
    );
  }

  /// サーバーの動画は、落とさずにそのまま再生する。渡せなければ false
  Future<bool> _stream(ServerFs f, FEntry e) async {
    try {
      var mime = mimeOf(e.name);
      if (!mime.startsWith('video/')) mime = 'video/*';
      return await channel.invokeMethod('openUrl', {'url': f.urlFor(e.path), 'mime': mime}) == 'ok';
    } catch (_) {
      return false;
    }
  }

  void _extract(List<FEntry> items) {
    if (Jobs.running) pcToast(context, '今の処理が終わったら解凍します');
    extractAll(fs, items);
  }

  /// 進み具合と速度を出しながら端末へ落とす
  Future<void> _fetch(ServerFs f, Progress p, FEntry e, String to) {
    final clock = Stopwatch()..start();
    var shown = 0;
    p.done = 0;
    p.total = e.size;
    p.info = '0 B / ${fmtSize(e.size)}';
    p.update();
    return f.download(e.path, to, cancelled: () => p.cancel, onBytes: (got, want) {
      final ms = clock.elapsedMilliseconds;
      final all = want ?? e.size;
      if (ms - shown < 300 && got != all) return;
      shown = ms;
      final speed = ms > 0 ? got * 1000 ~/ ms : 0;
      p.total = all;
      p.done = got > all ? all : got;
      p.info = '${fmtSize(got)} / ${fmtSize(all)}（${fmtSize(speed)}/秒）';
      p.update();
    });
  }

  Future<void> _openExternal(FEntry e, {bool confirmed = false}) async {
    var path = e.path;
    final f = fs;
    if (f is ServerFs) {
      // 誤タップで長く待たないように、圧縮ファイルと大きいものは先に聞く
      final archive = kindOf(e.name) == 'zip';
      if (!confirmed && (archive || e.size >= 50 * 1024 * 1024)) {
        final ok = await pcConfirm(context, archive ? '圧縮ファイル' : '大きなファイル',
            '${e.name}\n${fmtSize(e.size)} あります。端末に落としてから開きます。続けますか？', ok: '続ける');
        if (!ok || !mounted) return;
      }
      final tmp = '${Directory.systemTemp.path}/fm_open_${e.name}';
      final ok = await _busy('${f.label}から取得中', (p) async {
        p.text = e.name;
        p.update();
        await _fetch(f, p, e, tmp);
        if (p.cancel) throw FsError('中止しました');
      }, cancelable: true);
      if (!ok) return;
      path = tmp;
    }
    try {
      final r = await channel.invokeMethod('open', {'path': path, 'mime': mimeOf(e.name)});
      if (!mounted) return;
      if (r == 'need_permission') {
        pcToast(context, '「提供元不明のアプリ」の許可を出してから、もう一度開いてください');
      } else if (r is String && r.startsWith('error')) {
        pcToast(context, '開けるアプリがありません');
      }
    } catch (err) {
      if (mounted) pcToast(context, '開けませんでした: $err');
    }
  }

  // ---------- 他のアプリへ渡す ----------
  Future<void> _give(List<FEntry> items) async {
    if (items.isEmpty) return;
    if (items.any((e) => e.isDir)) {
      pcToast(context, '渡せるのはファイルだけです');
      return;
    }
    if (!Launch.multiple && items.length > 1) {
      pcToast(context, '渡せるのは1件だけです');
      return;
    }
    if (!items.every((e) => Launch.accepts(e.name))) {
      pcToast(context, '相手のアプリが受け取れない種類のファイルです');
      return;
    }
    var paths = [for (final e in items) e.path];
    final f = fs;
    if (f is DiskFs) {
      final dir = Directory.systemTemp.createTempSync('fm_pick');
      paths = [];
      for (var i = 0; i < items.length; i++) {
        Directory('${dir.path}/$i').createSync();
        final out = '${dir.path}/$i/${items[i].name}';
        File(out).writeAsBytesSync(f.readFile(items[i].path), flush: true);
        paths.add(out);
      }
    }
    if (f is ServerFs) {
      final dir = Directory.systemTemp.createTempSync('fm_pick');
      paths = [for (var i = 0; i < items.length; i++) '${dir.path}/$i/${items[i].name}'];
      final ok = await _busy('${f.label}から取得中', (p) async {
        for (var i = 0; i < items.length; i++) {
          p.text = items.length > 1 ? '(${i + 1}/${items.length}) ${items[i].name}' : items[i].name;
          p.update();
          Directory('${dir.path}/$i').createSync();
          await _fetch(f, p, items[i], paths[i]);
          if (p.cancel) throw FsError('中止しました');
        }
      }, cancelable: true);
      if (!ok) return;
    }
    try {
      final r = await channel.invokeMethod('pickDone', {'paths': paths});
      if (r != 'ok' && mounted) pcToast(context, '渡せませんでした: $r');
    } catch (err) {
      if (mounted) pcToast(context, '渡せませんでした: $err');
    }
  }

  Widget _pickBar() {
    return Container(
      padding: const EdgeInsets.all(6),
      decoration: const BoxDecoration(color: kBg, border: Border(top: BorderSide(color: kYellow, width: 2))),
      child: Row(
        children: [
          Expanded(child: PcBtn('これを渡す（${_sel.length}件）', bg: kYellow, onTap: () => _give(_selected()))),
          const SizedBox(width: 6),
          PcBtn('取消', onTap: () => setState(_sel.clear)),
        ],
      ),
    );
  }

  // ---------- 操作 ----------
  void _copy(bool cut) {
    final items = _selected();
    if (items.isEmpty) return;
    Clip.set(fs, items, cut);
    setState(_sel.clear);
    pcToast(context, '${items.length}件を${cut ? '切り取り' : 'コピー'}しました。貼り付けたいフォルダを開いて「ここに貼付」');
  }

  Future<void> _paste() async {
    if (!Clip.has || _flat) return;
    if (fs.isServer && _cur.isEmpty) {
      pcToast(context, '${fs.label}は、中のフォルダを開いてから貼り付けてください');
      return;
    }
    final src = Clip.fs!;
    final items = Clip.items;
    final cut = Clip.cut;
    // 解析のホットフォルダへ入れるときは、先に指示を選ぶ
    Future<void> Function(String)? before;
    final f = fs;
    if (f is ServerFs && f.id == 'S' && _cur == kHotAiIn) {
      final memo = await pickHotMemo(context, items);
      if (memo == null || !mounted) return;
      before = (name) => writeHotMemo(f, name, memo);
    }
    if (!Launch.saving) {
      _pasteBehind(src, items, cut, before);
      return;
    }
    var stopped = false;
    var skipped = 0;
    var placed = <String>[];
    final ok = await _busy(Launch.saving ? '保存中' : (cut ? '移動中' : 'コピー中'), (p) async {
      await transfer(src, fs, items, _cur, cut, p, ask: (n, can) => askClash(context, fs, _cur, n, can), before: before);
      stopped = p.cancel;
      skipped = p.skipped;
      placed = p.placed;
    }, cancelable: true);
    if (Launch.saving && ok && !stopped && mounted) {
      await pcAlert(context, '保存しました', '${items.length - skipped}件');
      await Launch.close();
      return;
    }
    // 終わったら下の貼り付けの帯を閉じる。コピーが失敗・中止のときは、やり直せるように残す
    if (cut || (ok && !stopped)) Clip.clear();
    _markChanged();
    if (!mounted) return;
    setState(() {
      _query = '';
      _searching = false;
      _qc.clear();
      _hit
        ..clear()
        ..addAll([for (final n in placed) fs.join(_cur, n)]);
    });
    await _load();
    await _reveal();
  }

  /// 貼り付けを裏で動かす（その間もほかの操作ができる）
  void _pasteBehind(Fs src, List<FEntry> items, bool cut, Future<void> Function(String)? before) {
    final dst = fs;
    final dir = _cur;
    Clip.clear();
    if (Jobs.running) pcToast(context, '今の転送が終わったら始めます');
    Jobs.add(Job(
      title: cut ? '移動' : 'コピー',
      srcFs: src,
      srcPaths: [for (final e in items) e.path],
      run: (p) => transfer(src, dst, items, dir, cut, p, ask: (n, can) => askClashAnywhere(dst, dir, n, can), before: before),
      done: (ok, p) {
        // 失敗・中止のときは、やり直せるように貼り付けの帯を戻す
        if (!ok && !Clip.has) Clip.set(src, items, cut);
        Changes.bump(this);
        if (!mounted) return;
        _changed = true;
        final here = _cur == dir;
        if (here) {
          _hit
            ..clear()
            ..addAll([for (final n in p.placed) dst.join(dir, n)]);
        }
        unawaited(_load().then((_) => here ? _reveal() : null));
      },
    ));
  }

  /// 貼り付けたもののうち、一覧でいちばん上にあるところまでスクロールする
  Future<void> _reveal() async {
    if (_hit.isEmpty) return;
    for (var i = 0; i < 20; i++) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || !_lc.hasClients) return;
      final shown = _visible();
      final at = shown.indexWhere((e) => _hit.contains(e.path));
      if (at < 0) return;
      final c = _ctx[at];
      if (c != null && c.mounted) {
        await Scrollable.ensureVisible(c, alignment: 0.4, duration: const Duration(milliseconds: 250));
        return;
      }
      // まだ画面に作られていないので、見当をつけて近づく
      final built = [
        for (final k in _ctx.entries)
          if (k.value.mounted) k.key
      ];
      if (built.isEmpty) return;
      final mid = built.reduce((a, b) => a + b) / built.length;
      final pos = _lc.position;
      final each = (pos.maxScrollExtent + pos.viewportDimension) / shown.length;
      _lc.jumpTo((pos.pixels + (at - mid) * each).clamp(0.0, pos.maxScrollExtent).toDouble());
    }
  }

  Future<void> _delete() async {
    final items = _selected();
    if (items.isEmpty) return;
    if (Jobs.uses(fs, [for (final e in items) e.path])) {
      pcToast(context, '転送中のものは削除できません');
      return;
    }
    final one = items.length == 1 ? '\n${items.first.name}' : '';
    final ok = await pcConfirm(context, '削除', '${items.length}件を削除しますか？$one\n${fs.deleteNoteFor(items.first.path)}', ok: '削除', danger: true);
    if (!ok) return;
    final paths = [for (final e in items) e.path];
    await _busy('削除中', (p) => fs.delete(paths));
    _markChanged();
    if (mounted) setState(_sel.clear);
    await _load();
  }

  Future<void> _rename() async {
    final items = _selected();
    if (items.length != 1) {
      pcToast(context, '名前を変えるのは1件だけ選んでください');
      return;
    }
    final e = items.first;
    if (Jobs.uses(fs, [e.path])) {
      pcToast(context, '転送中のものは名前を変えられません');
      return;
    }
    final n = await pcPrompt(context, '名前を変える', initial: e.name, ok: '変更');
    if (n == null) return;
    final name = n.trim();
    if (name.isEmpty || name == e.name) return;
    if (name.contains('/')) {
      if (mounted) await pcAlert(context, '名前が正しくありません', '「/」は使えません');
      return;
    }
    await _busy('変更中', (p) => fs.rename(e.path, name));
    _markChanged();
    if (mounted) setState(_sel.clear);
    await _load();
  }

  Future<void> _mkdir() async {
    final n = await pcPrompt(context, '新しいフォルダ', hint: 'フォルダ名', ok: '作る');
    if (n == null) return;
    final name = n.trim();
    if (name.isEmpty || name.contains('/')) return;
    await _busy('作成中', (p) => fs.mkdir(fs.join(_cur, name)));
    _markChanged();
    await _load();
  }

  Future<void> _share() async {
    final files = [
      for (final e in _selected())
        if (!e.isDir) e.path
    ];
    if (files.isEmpty) {
      pcToast(context, '共有できるのはファイルだけです');
      return;
    }
    try {
      final d = fs;
      if (d is DiskFs) {
        final dir = Directory.systemTemp.createTempSync('fm_open_share');
        final out = <String>[];
        for (final e in _selected()) {
          if (e.isDir) continue;
          final f = '${dir.path}/${e.name}';
          File(f).writeAsBytesSync(d.readFile(e.path), flush: true);
          out.add(f);
        }
        await channel.invokeMethod('share', {'paths': out});
        return;
      }
      await channel.invokeMethod('share', {'paths': files});
    } catch (err) {
      if (mounted) pcToast(context, '共有できませんでした: $err');
    }
  }

  Future<void> _saveToDevice() async {
    final items = _selected();
    if (items.isEmpty) return;
    final dest = '${Cfg.root}/Download';
    final src = fs;
    setState(_sel.clear);
    if (Jobs.running) pcToast(context, '今の転送が終わったら始めます');
    Jobs.add(Job(
      title: '端末へ保存',
      srcFs: src,
      srcPaths: [for (final e in items) e.path],
      run: (p) => transfer(src, localFs, items, dest, false, p, ask: (n, can) => askClashAnywhere(localFs, dest, n, can)),
      done: (ok, p) => Changes.bump(Object()),
    ));
  }

  Future<void> _info() async {
    final items = _selected();
    if (items.isEmpty) return;
    String body;
    String paths;
    if (items.length == 1) {
      final e = items.first;
      body = '名前: ${e.name}\n種類: ${e.isDir ? 'フォルダ' : (extOf(e.name).isEmpty ? 'ファイル' : '${extOf(e.name)} ファイル')}'
          '${e.isDir ? '' : '\nサイズ: ${fmtSize(e.size)} (${e.size} B)'}\n更新: ${fmtDate(e.mtime)}';
      paths = e.path;
    } else {
      var sum = 0;
      for (final e in items) {
        if (!e.isDir) sum += e.size;
      }
      body = '${items.length}件を選択中\nファイルの合計: ${fmtSize(sum)}\n（フォルダの中身は含みません）';
      paths = items.map((e) => e.path).join('\n');
    }
    var copied = false;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => pcDialog(
          ctx,
          '詳細',
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(body, style: const TextStyle(color: kTxt, fontSize: 15, height: 1.4)),
              const SizedBox(height: 12),
              Text(items.length == 1 ? '場所（タップでコピー）' : '場所（タップでまとめてコピー）',
                  style: const TextStyle(color: kMut, fontSize: 12)),
              const SizedBox(height: 4),
              InkWell(
                onTap: () async {
                  await Clipboard.setData(ClipboardData(text: paths));
                  setD(() => copied = true);
                },
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(border: Border.all(color: copied ? kGreen : kCyan, width: 2)),
                  child: Text(copied ? '✔ コピーしました\n$paths' : paths,
                      style: TextStyle(color: copied ? kGreen : kCyan, fontSize: 14, height: 1.4)),
                ),
              ),
            ],
          ),
          [PcBtn('閉じる', bg: kYellow, onTap: () => Navigator.pop(ctx))],
        ),
      ),
    );
  }

  Future<void> _more() async {
    final items = <MapEntry<String, String>>[];
    final picked = _selected();
    if (!fs.isServer) items.add(const MapEntry('共有', 'share'));
    if (fs.isServer || fs.isDisk) items.add(const MapEntry('端末の Download へ保存', 'save'));
    if (!fs.isDisk && picked.length == 1 && !picked.first.isDir && (isDiskName(picked.first.name) || maybeDiskName(picked.first.name))) {
      items.add(const MapEntry('ディスクとして開く', 'disk'));
    }
    if (canExtractOn(fs) && picked.isNotEmpty && picked.every(canExtract)) items.add(const MapEntry('解凍する', 'extract'));
    if (fs.id == 'S' && _cur == kHotAiIn) items.add(const MapEntry('解析の指示を出し直す', 'memo'));
    if (canExtractOn(fs) && picked.isNotEmpty && !_flat && !(fs.isServer && _cur.isEmpty)) {
      items.add(const MapEntry('zip に圧縮する', 'zip'));
    }
    items.add(const MapEntry('詳細', 'info'));
    final r = await pcPick<String>(context, 'その他', items);
    if (r == 'share') await _share();
    if (r == 'save') await _saveToDevice();
    if (r == 'info') await _info();
    if (r == 'disk' && picked.length == 1) {
      setState(_sel.clear);
      await _openDisk(picked.first);
    }
    final f = fs;
    if (r == 'memo' && f is ServerFs && mounted) {
      final targets = [for (final e in picked) if (!e.name.endsWith('.memo')) e];
      if (targets.isEmpty) return;
      final memo = await pickHotMemo(context, targets);
      if (memo == null || !mounted) return;
      setState(_sel.clear);
      final ok = await _busy('指示を書いています', (p) async {
        for (final e in targets) {
          await writeHotMemo(f, e.name, memo);
        }
      });
      _markChanged();
      await _load();
      if (ok && mounted) pcToast(context, '指示を出しました。1分ほどで解析が始まります');
    }
    if (r == 'extract') {
      setState(_sel.clear);
      _extract(picked);
    }
    if (r == 'zip' && mounted) await _zip(picked);
  }

  Future<void> _zip(List<FEntry> items) async {
    final first = items.first;
    var stem = first.name;
    if (!first.isDir && stem.lastIndexOf('.') > 0) stem = stem.substring(0, stem.lastIndexOf('.'));
    if (items.length > 1) stem = _cur == widget.rootPath || _cur.isEmpty ? 'まとめ' : fs.basename(_cur);
    final n = await pcPrompt(context, 'zip の名前', initial: '$stem.zip', ok: '圧縮');
    if (n == null || !mounted) return;
    var name = n.trim();
    if (name.isEmpty || name.contains('/')) return;
    if (!name.toLowerCase().endsWith('.zip')) name = '$name.zip';
    setState(_sel.clear);
    if (Jobs.running) pcToast(context, '今の処理が終わったら圧縮します');
    compressTo(fs, items, _cur, name);
  }

  /// 分割の反対側のフォルダへ送る
  Future<void> _send(bool cut) async {
    final t = widget.target?.call();
    final items = _selected();
    if (t == null || items.isEmpty) {
      pcToast(context, '反対側は、フォルダを開いてください');
      return;
    }
    Future<void> Function(String)? before;
    final d = t.fs;
    if (d is ServerFs && d.id == 'S' && t.dir == kHotAiIn) {
      final memo = await pickHotMemo(context, items);
      if (memo == null || !mounted) return;
      before = (name) => writeHotMemo(d, name, memo);
    }
    setState(_sel.clear);
    if (Jobs.running) pcToast(context, '今の転送が終わったら始めます');
    final src = fs;
    Jobs.add(Job(
      title: cut ? '移動' : 'コピー',
      srcFs: src,
      srcPaths: [for (final e in items) e.path],
      run: (p) => transfer(src, t.fs, items, t.dir, cut, p, ask: (n, can) => askClashAnywhere(t.fs, t.dir, n, can), before: before),
      done: (ok, p) => Changes.bump(Object()),
    ));
  }

  Future<void> _sortMenu() async {
    final r = await pcPick<String>(context, '並び替え', const [
      MapEntry('名前（あ→ん）', 'name:1'),
      MapEntry('名前（ん→あ）', 'name:0'),
      MapEntry('日付（新しい順）', 'date:0'),
      MapEntry('日付（古い順）', 'date:1'),
      MapEntry('サイズ（大きい順）', 'size:0'),
      MapEntry('サイズ（小さい順）', 'size:1'),
    ]);
    if (r == null) return;
    final p = r.split(':');
    setState(() {
      _sort = p[0];
      _asc = p[1] == '1';
    });
  }

  Future<void> _menu() async {
    final items = <MapEntry<String, String>>[];
    final dk = fs;
    if (dk is DiskFs) {
      if (dk.editable && dk.modified) items.add(const MapEntry('ディスクを保存（未保存の変更あり）', 'dsave'));
      if (dk.editable) items.add(const MapEntry('システムを移す（コピーしたディスクから）', 'dsys'));
      items.add(const MapEntry('ディスクの情報', 'dinfo'));
      items.add(const MapEntry('PMDの曲データを探す', 'dpmd'));
    }
    if (!_flat && !(fs.isServer && _cur.isEmpty) && !(dk is DiskFs && !dk.editable)) {
      items.add(const MapEntry('新しいフォルダ', 'mkdir'));
    }
    if (widget.folders) items.add(MapEntry(_group ? 'フォルダ分けせず全部表示' : 'フォルダごとに表示', 'group'));
    items.add(const MapEntry('並び替え', 'sort'));
    items.add(MapEntry(_grid ? 'リスト表示にする' : 'サムネイル表示にする', 'view'));
    items.add(MapEntry(Cfg.showHidden ? '隠しファイルを隠す' : '隠しファイルを表示', 'hidden'));
    items.add(MapEntry(Cfg.preview ? 'プレビュー欄を使わない' : 'プレビュー欄を使う', 'preview'));
    items.add(const MapEntry('更新', 'reload'));
    if (fs.id == 'S') items.add(const MapEntry('サーバーのゴミ箱を空にする', 'trash'));
    final r = await pcPick<String>(context, 'メニュー', items);
    if (r == null) return;
    switch (r) {
      case 'dsave':
        await _saveDisk();
        break;
      case 'dsys':
        await _diskSystem();
        break;
      case 'dinfo':
        await _diskInfo();
        break;
      case 'dpmd':
        _diskPmd();
        break;
      case 'mkdir':
        await _mkdir();
        break;
      case 'group':
        setState(() {
          _group = !_group;
          _folder = null;
        });
        break;
      case 'sort':
        await _sortMenu();
        break;
      case 'view':
        setState(() => _grid = !_grid);
        break;
      case 'hidden':
        setState(() => Cfg.showHidden = !Cfg.showHidden);
        await Cfg.save();
        break;
      case 'preview':
        setState(() {
          Cfg.preview = !Cfg.preview;
          _peek = null;
        });
        await Cfg.save();
        break;
      case 'reload':
        await _load();
        break;
      case 'trash':
        final f = fs;
        if (f is ServerFs) {
          final ok = await pcConfirm(context, 'ゴミ箱を空にする', 'サーバーの ~/.fm_trash の中身を完全に消します。元に戻せません。', ok: '空にする', danger: true);
          if (ok && mounted) {
            await _busy('削除中', (p) => f.emptyTrash());
          }
        }
        break;
    }
  }

  // ---------- 見た目 ----------
  Widget _thumb(FEntry e, double size, {bool big = false}) {
    final ic = iconFor(e);
    final icon = Px(ic.icon, color: ic.color, size: size * 0.55);
    return SizedBox(
      width: size,
      height: size,
      child: thumbImage(fs, e, cache: big ? 260 : 120, fallback: Center(child: icon)),
    );
  }

  // 今いるフォルダの名前をタイトルにする（タブの中で移動しても合わせる）
  String _titleText() {
    if (_folder != null) return _folder == Cfg.root ? '（直下）' : fs.basename(_folder!);
    if (_flat || _cur.isEmpty || _cur == widget.rootPath) return widget.title;
    return fs.basename(_cur);
  }

  Widget _check(bool on) {
    return Container(
      width: 26,
      height: 26,
      margin: const EdgeInsets.only(left: 8),
      alignment: Alignment.center,
      decoration: BoxDecoration(color: on ? kCyan : kBg, border: Border.all(color: kLine, width: 2)),
      child: on ? const Px('check', color: Colors.black, size: 20) : null,
    );
  }

  String _where(FEntry e) {
    final p = fs.parent(e.path);
    return p.startsWith(Cfg.root) ? p.substring(Cfg.root.length).replaceFirst('/', '') : p;
  }

  /// ls -l 風の行。絵はプレビュー欄とサムネイル表示に任せて、文字だけ
  Widget _row(FEntry e, List<FEntry> shown) {
    final on = _sel.contains(e.path);
    var sub = '${e.isDir ? 'drwx' : '-rw-'}  ${e.isDir ? '' : '${fmtSize(e.size)}  '}${fmtDate(e.mtime)}';
    if (_flat && _folder == null) sub = '$sub\n${_where(e)}';
    final ic = iconFor(e);
    final color = e.isDir ? kDirBlue : (ic.color == kMut ? kTxt : ic.color);
    return Material(
      color: on || _hit.contains(e.path) || _peek?.path == e.path ? kSel : kBg,
      child: InkWell(
        onTap: () => _tap(e, shown),
        onLongPress: () => _toggle(e),
        child: Container(
          constraints: const BoxConstraints(minHeight: 52),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(e.isDir ? '${e.name}/' : e.name,
                        maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: color, fontSize: 16)),
                    Text(sub, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kMut, fontSize: 11)),
                  ],
                ),
              ),
              if (_sel.isNotEmpty) _check(on),
            ],
          ),
        ),
      ),
    );
  }

  Widget _cell(FEntry e, List<FEntry> shown) {
    final on = _sel.contains(e.path);
    return InkWell(
      onTap: () => _tap(e, shown),
      onLongPress: () => _toggle(e),
      child: Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: on || _hit.contains(e.path) || _peek?.path == e.path ? kSel : kBg,
          border: Border.all(color: on ? kCyan : const Color(0xFF262626), width: on ? 2 : 1),
        ),
        child: Column(
          children: [
            Expanded(
              child: LayoutBuilder(
                builder: (c, k) => Center(child: _thumb(e, k.maxHeight < k.maxWidth ? k.maxHeight : k.maxWidth, big: true)),
              ),
            ),
            const SizedBox(height: 4),
            Text(e.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(color: e.isDir ? kDirBlue : kTxt, fontSize: 12)),
          ],
        ),
      ),
    );
  }

  /// フォルダの一覧を出す画面か（検索中は見つかったファイルを直接出す）
  bool get _folderList => _group && _folder == null && _query.isEmpty && _sel.isEmpty;

  Widget _folders(List<FEntry> shown) {
    final map = <String, List<FEntry>>{};
    for (final e in shown) {
      map.putIfAbsent(fs.parent(e.path), () => <FEntry>[]).add(e);
    }
    // 並び替えの指定をフォルダにも使う（日付=いちばん新しい中身、サイズ=合計）
    final dirs = map.keys.toList();
    final size = {for (final d in dirs) d: map[d]!.fold<int>(0, (a, e) => a + e.size)};
    final date = {for (final d in dirs) d: map[d]!.fold<int>(0, (a, e) => e.mtime > a ? e.mtime : a)};
    dirs.sort((a, b) {
      final r = _sort == 'date'
          ? date[a]!.compareTo(date[b]!)
          : _sort == 'size'
              ? size[a]!.compareTo(size[b]!)
              : fs.basename(a).toLowerCase().compareTo(fs.basename(b).toLowerCase());
      return _asc ? r : -r;
    });
    return RefreshIndicator(
      color: kCyan,
      backgroundColor: kBg,
      onRefresh: _load,
      child: ListView.builder(
        key: const PageStorageKey<String>('folders'), // 戻ったときに同じ位置にする
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: dirs.length,
        itemBuilder: (c, i) => _folderRow(dirs[i], map[dirs[i]]!, size[dirs[i]]!),
      ),
    );
  }

  Widget _folderRow(String dir, List<FEntry> files, int size) {
    final sample = files.firstWhere(hasThumb, orElse: () => files.first);
    final name = dir == Cfg.root ? '（直下）' : fs.basename(dir);
    return InkWell(
      onTap: () => setState(() => _folder = _lastFolder = dir),
      child: Container(
        constraints: const BoxConstraints(minHeight: 66),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
            color: dir == _lastFolder ? kSel : null,
            border: const Border(bottom: BorderSide(color: Color(0xFF262626)))),
        child: Row(
          children: [
            hasThumb(sample)
                ? _thumb(sample, 50)
                : const SizedBox(width: 50, height: 50, child: Center(child: Px('folder', color: kYellow, size: 32))),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kYellow, fontSize: 16)),
                  const SizedBox(height: 2),
                  Text('${files.length}件   ${fmtSize(size)}\n${_where(files.first)}',
                      maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kMut, fontSize: 12)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _crumbs() {
    final cs = fs.crumbs(_cur);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_cc.hasClients) _cc.jumpTo(_cc.position.maxScrollExtent);
    });
    return GestureDetector(
      onLongPress: () async {
        if (_cur.isEmpty) return;
        await Clipboard.setData(ClipboardData(text: _cur));
        if (mounted) pcToast(context, 'フォルダのパスをコピーしました');
      },
      child: Container(
      height: 42,
      width: double.infinity,
      decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: kLine, width: 2))),
      child: SingleChildScrollView(
        controller: _cc,
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Row(
          children: [
            for (int i = 0; i < cs.length; i++) ...[
              if (i > 0) const Text('›', style: TextStyle(color: kMut, fontSize: 18)),
              InkWell(
                onTap: () {
                  if (cs[i].path != _cur) _go(cs[i].path);
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                  child: Text(cs[i].label,
                      style: TextStyle(color: i == cs.length - 1 ? kYellow : kCyan, fontSize: 15, fontWeight: FontWeight.bold)),
                ),
              ),
            ]
          ],
        ),
      ),
      ),
    );
  }

  Widget _body(List<FEntry> shown) {
    if (_loading) {
      return const Center(child: Text('読み込み中…', style: TextStyle(color: kCyan, fontSize: 17)));
    }
    if (_err != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_err!, textAlign: TextAlign.center, style: const TextStyle(color: kRed, fontSize: 15, height: 1.4)),
              const SizedBox(height: 16),
              PcBtn('もう一度', onTap: _load, width: 160),
            ],
          ),
        ),
      );
    }
    if (shown.isEmpty) {
      return Center(
        child: Text(_query.isNotEmpty ? '見つかりません' : 'ファイルがありません', style: const TextStyle(color: kMut, fontSize: 16)),
      );
    }
    if (_folderList) return _folders(shown);
    Widget list;
    if (_grid) {
      list = GridView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(6),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 3, mainAxisSpacing: 6, crossAxisSpacing: 6, childAspectRatio: 0.82),
        controller: _lc,
        itemCount: shown.length,
        itemBuilder: (c, i) => Builder(builder: (x) {
          _ctx[i] = x;
          return _cell(shown[i], shown);
        }),
      );
    } else {
      list = ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        controller: _lc,
        itemCount: shown.length,
        itemBuilder: (c, i) => Builder(builder: (x) {
          _ctx[i] = x;
          return _row(shown[i], shown);
        }),
      );
    }
    return RefreshIndicator(color: kCyan, backgroundColor: kBg, onRefresh: _load, child: list);
  }

  Widget _selBar() {
    Widget b(String t, VoidCallback f, {Color bg = kBtn}) => Expanded(
          child: Padding(padding: const EdgeInsets.symmetric(horizontal: 3), child: PcBtn(t, onTap: f, bg: bg, fontSize: 13)),
        );
    final dk = fs;
    final ro = dk is DiskFs && !dk.editable; // 取り出し専用のディスク
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: const BoxDecoration(color: kBg, border: Border(top: BorderSide(color: kRule, width: 1))),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.target != null)
            Row(children: [
              b('反対側へコピー', () => _send(false), bg: kYellow),
              if (!ro) b('反対側へ移動', () => _send(true), bg: kYellow),
            ]),
          Row(
            children: [
              b('コピー', () => _copy(false)),
              if (!ro) b('移動', () => _copy(true)),
              if (!ro) b('削除', _delete, bg: kRed),
              if (!ro) b('名前', _rename),
              b('その他', _more),
            ],
          ),
        ],
      ),
    );
  }

  Widget _pasteBar() {
    return Container(
      padding: const EdgeInsets.all(6),
      decoration: const BoxDecoration(color: kBg, border: Border(top: BorderSide(color: kYellow, width: 2))),
      child: Row(
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(left: 4),
              child: Text(
                  Launch.saving
                      ? '受け取った ${Clip.items.length}件'
                      : '${Clip.cut ? '移動' : 'コピー'} ${Clip.items.length}件\n（${Clip.fs!.label}から）',
                  style: const TextStyle(color: kYellow, fontSize: 13, height: 1.3)),
            ),
          ),
          PcBtn(Launch.saving ? 'ここに保存' : 'ここに貼付', bg: kYellow, onTap: _paste),
          const SizedBox(width: 6),
          PcBtn('取消', onTap: Launch.saving ? Launch.close : Clip.clear),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final shown = _visible();
    final selecting = _sel.isNotEmpty;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && widget.active) _back();
      },
      child: Scaffold(
        backgroundColor: kBg,
        body: SafeArea(
          top: !widget.embedded,
          child: Column(
            children: [
              PcBar(
                height: widget.compact ? 40 : 52,
                leading: BarIcon(selecting ? 'close' : 'arrow_back', onTap: _back),
                title: Text(selecting ? '${_sel.length}件 選択中' : _titleText()),
                actions: selecting
                    ? [
                        BarIcon('select_all', onTap: () => setState(() => _sel.addAll(shown.map((e) => e.path)))),
                      ]
                    : [
                        BarIcon('search', onTap: () => setState(() => _searching = !_searching)),
                        if (widget.onPin != null && !widget.compact)
                          BarIcon(widget.pinned ? 'push_pin' : 'push_pin_outlined',
                              color: widget.pinned ? kYellow : kTxt, onTap: widget.onPin),
                        BarIcon('more_vert', onTap: _menu),
                      ],
              ),
              if (Launch.mode != 'main')
                Container(
                  width: double.infinity,
                  color: kYellow,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  child: Text(Launch.banner,
                      style: const TextStyle(color: Colors.black, fontSize: 13, fontWeight: FontWeight.bold)),
                ),
              if (!_flat) _crumbs(),
              if (_searching)
                Container(
                  color: kBg,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: TextField(
                    controller: _qc,
                    autofocus: true,
                    style: const TextStyle(color: kTxt, fontSize: 16, fontFamily: kMono),
                    cursorColor: kCyan,
                    onChanged: (v) => setState(() => _query = v),
                    decoration: const InputDecoration(
                      hintText: 'このフォルダ内を検索',
                      hintStyle: TextStyle(color: kMut),
                      prefixIcon: Px('search', color: kCyan),
                      enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: kLine, width: 2)),
                      focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: kCyan, width: 2)),
                    ),
                  ),
                ),
              if (_peek != null && Cfg.preview && !widget.compact && !selecting)
                PreviewPane(
                  fs: fs,
                  entry: _peek!,
                  height: MediaQuery.of(context).size.height * 0.3,
                  onOpen: () => _tap(_peek!, shown),
                  onClose: () => setState(() => _peek = null),
                ),
              Expanded(child: _body(shown)),
              if (selecting)
                Launch.picking ? _pickBar() : _selBar()
              else if (Clip.has && !_flat)
                _pasteBar(),
            ],
          ),
        ),
      ),
    );
  }
}
