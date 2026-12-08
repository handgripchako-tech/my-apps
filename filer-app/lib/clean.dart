// 掃除の画面（前の「掃除」アプリの機能を取り込んだもの）
import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'browser.dart' show iconFor;
import 'cleanscan.dart';
import 'fs.dart';
import 'ops.dart';
import 'ui.dart';
import 'viewers.dart';

const _labels = ['APK', 'ゴミ', '重複', '大きい', '空フォルダ', 'アプリ', '画像', '動画', '音楽', '文書', '圧縮'];
const _apk = 0, _dup = 2, _empty = 4, _appsTab = 5, _kindTab = 6; // _kindTab 以降は cleanKinds の順
const _sorts = ['大きい順', '新しい順', '古い順', '名前順'];

class _App {
  _App(Map m)
      : pkg = '${m['pkg']}',
        label = '${m['label']}',
        version = '${m['version'] ?? ''}',
        size = (m['size'] as num?)?.toInt() ?? 0,
        lastUsed = (m['lastUsed'] as num?)?.toInt() ?? 0,
        installed = (m['installed'] as num?)?.toInt() ?? 0,
        icon = m['icon'] as Uint8List?;
  final String pkg;
  final String label;
  final String version;
  final int size;
  final int lastUsed;
  final int installed;
  final Uint8List? icon;
}

/// 自作アプリの 1.0.N は vN にそろえる
String _ver(Object? v) {
  final s = '${v ?? ''}';
  if (s.isEmpty) return '';
  final m = RegExp(r'^1\.0\.(\d+)$').firstMatch(s);
  return 'v${m?.group(1) ?? s}';
}

String _day(int ms) => fmtDate(ms).split(' ').first;

class CleanPage extends StatefulWidget {
  const CleanPage({super.key});
  @override
  State<CleanPage> createState() => _CleanPageState();
}

class _CleanPageState extends State<CleanPage> with WidgetsBindingObserver {
  final List<List<Found>?> _res = List<List<Found>?>.filled(_labels.length, null); // _appsTab の分は使わない
  final Map<String, Future<Uint8List?>> _videoThumbs = {};
  int _sort = 0;
  List<_App>? _apps;
  bool _usage = false;
  bool _loadingApps = false;
  bool _scanning = false;
  bool _deleting = false;
  int _tab = _apk;
  String _status = '古いAPK・ゴミ・重複などと、種類ごとのファイルを調べます。';
  int _free = 0;
  int _total = 0;
  Isolate? _iso;
  ReceivePort? _port;
  int _run = 0;
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _storage();
    _scan();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stop();
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // アンインストールや許可の画面から戻ったときに最新にする
    if (state == AppLifecycleState.resumed && _tab == _appsTab) _loadApps();
  }

  Future<void> _storage() async {
    try {
      final m = await channel.invokeMethod('storage', {'path': Cfg.root});
      if (m is Map && mounted) {
        setState(() {
          _total = (m['total'] as num?)?.toInt() ?? 0;
          _free = (m['free'] as num?)?.toInt() ?? 0;
        });
      }
    } catch (_) {}
  }

  void _stop() {
    _run++;
    _iso?.kill(priority: Isolate.immediate);
    _iso = null;
    _port?.close();
    _port = null;
  }

  void _cancel() {
    _stop();
    setState(() {
      _scanning = false;
      _status = '中止しました。調べ終わった分だけ表示しています。';
    });
  }

  Future<void> _scan() async {
    _stop();
    final run = _run;
    final port = ReceivePort();
    _port = port;
    setState(() {
      _scanning = true;
      _res.fillRange(0, _res.length, null);
      _status = '調べています…';
    });
    port.listen((m) async {
      if (run != _run || !mounted) return;
      if (m is! List) return;
      if (m[0] == 'p') {
        setState(() => _status = m[1] as String);
      } else if (m[0] == 'files') {
        final apks = (m[1] as List).cast<Found>();
        setState(() {
          _res[1] = (m[2] as List).cast<Found>();
          _res[3] = (m[3] as List).cast<Found>();
          _res[_empty] = (m[4] as List).cast<Found>();
          final kinds = m[5] as List;
          for (var k = 0; k < cleanKinds.length; k++) {
            final l = (kinds[k] as List).cast<Found>();
            _applySort(l);
            _res[_kindTab + k] = l;
          }
        });
        final done = await _analyzeApks(apks);
        if (run == _run && mounted) setState(() => _res[_apk] = done);
      } else if (m[0] == 'dup') {
        final dup = (m[1] as List).cast<Found>();
        // APK の分析が終わるのを待ってから締める
        while (run == _run && mounted && _res[_apk] == null) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        if (run != _run || !mounted) return;
        _stop();
        setState(() {
          _res[_dup] = dup;
          _scanning = false;
          var sum = 0;
          for (final l in _res) {
            for (final f in l ?? const <Found>[]) {
              if (f.checked) sum += f.size;
            }
          }
          _status = 'スキャン完了。おすすめ（最初からチェック済み）は合計 ${fmtSize(sum)} です。';
        });
      } else {
        // 別スレッドがエラーで終わった（[エラー, 場所] が届く）
        _stop();
        setState(() {
          _scanning = false;
          _status = '最後まで調べられませんでした。';
        });
      }
    });
    try {
      final iso = await Isolate.spawn(scanIsolate, <Object>[port.sendPort, Cfg.root],
          onError: port.sendPort);
      if (run != _run) {
        iso.kill(priority: Isolate.immediate);
      } else {
        _iso = iso;
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _scanning = false;
        _status = '調べられませんでした: $e';
      });
    }
  }

  /// APK のアプリ名と版を調べて、消してよさそうなものにチェックを付ける
  Future<List<Found>> _analyzeApks(List<Found> apks) async {
    final info = <String, Map>{};
    try {
      for (var i = 0; i < apks.length; i += 20) {
        final l = await channel.invokeMethod('apkInfo', {
          'paths': [for (final f in apks.skip(i).take(20)) f.path]
        });
        for (final m in (l as List)) {
          info['${(m as Map)['path']}'] = m;
        }
      }
    } catch (_) {}
    // 同じアプリの中でいちばん新しい版
    final newest = <String, Found>{};
    int code(Found f) => (info[f.path]?['vCode'] as num?)?.toInt() ?? -1;
    for (final f in apks) {
      final pkg = info[f.path]?['pkg'] as String?;
      if (pkg == null) continue;
      final cur = newest[pkg];
      if (cur == null || code(f) > code(cur) || (code(f) == code(cur) && f.mtime > cur.mtime)) newest[pkg] = f;
    }
    final out = <Found>[];
    for (final f in apks) {
      final m = info[f.path];
      final pkg = m?['pkg'] as String?;
      var status = '読めないAPK（壊れている・途中まで）';
      var checked = false;
      if (pkg != null) {
        final inst = (m!['instCode'] as num?)?.toInt();
        if (inst != null && inst >= code(f)) {
          status = '入っている版 ${_ver(m['instName'])} と同じか古い';
          checked = true;
        } else if (!identical(newest[pkg], f)) {
          status = 'もっと新しいAPKがある';
          checked = true;
        } else if (inst != null) {
          status = '未更新（${_ver(m['instName'])} → ${_ver(m['vName'])}）';
        } else {
          status = 'インストールしていない';
        }
      }
      final x = Found(f.path, f.size, f.mtime, '$status\n${f.name}・${f.note}', checked);
      if (pkg != null) {
        x.title = '${m!['label'] ?? f.name} ${_ver(m['vName'])}';
        x.icon = m['icon'] as Uint8List?;
      }
      out.add(x);
    }
    out.sort((a, b) => a.checked == b.checked ? b.size.compareTo(a.size) : (a.checked ? -1 : 1));
    return out;
  }

  Future<void> _loadApps() async {
    if (_loadingApps) return;
    setState(() => _loadingApps = true);
    try {
      final m = await channel.invokeMethod('apps') as Map;
      final usage = m['usage'] == true;
      final l = [for (final a in (m['list'] as List)) _App(a as Map)];
      l.sort((a, b) => usage ? b.size.compareTo(a.size) : a.label.toLowerCase().compareTo(b.label.toLowerCase()));
      if (mounted) {
        setState(() {
          _usage = usage;
          _apps = l;
        });
      }
    } catch (e) {
      if (mounted) pcToast(context, 'アプリを調べられませんでした: $e');
    }
    if (mounted) setState(() => _loadingApps = false);
  }

  void _applySort(List<Found> l) {
    switch (_sort) {
      case 1:
        l.sort((a, b) => b.mtime.compareTo(a.mtime));
      case 2:
        l.sort((a, b) => a.mtime.compareTo(b.mtime));
      case 3:
        l.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      default:
        l.sort((a, b) => b.size.compareTo(a.size));
    }
  }

  Future<void> _pickSort() async {
    final r = await pcPick<int>(context, '並べ替え', [for (var i = 0; i < _sorts.length; i++) MapEntry(_sorts[i], i)]);
    if (r == null || !mounted) return;
    setState(() {
      _sort = r;
      for (var i = _kindTab; i < _res.length; i++) {
        final l = _res[i];
        if (l != null) _applySort(l);
      }
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  /// 消す前に中身を確かめる
  Future<void> _preview(Found f) async {
    if (kindOf(f.name) == 'image') {
      final imgs = [
        for (final x in _items)
          if (kindOf(x.name) == 'image') FEntry(x.name, x.path, false, x.size, x.mtime)
      ];
      final i = imgs.indexWhere((x) => x.path == f.path);
      await Navigator.push(context,
          MaterialPageRoute<void>(builder: (_) => ImageViewerPage(fs: localFs, items: imgs, index: i < 0 ? 0 : i)));
      return;
    }
    try {
      final r = await channel.invokeMethod('open', {'path': f.path, 'mime': mimeOf(f.name)});
      if (r != 'ok' && mounted) pcToast(context, '開けるアプリがありません');
    } catch (e) {
      if (mounted) pcToast(context, '開けませんでした: $e');
    }
  }

  Future<Uint8List?> _videoThumb(String path) => _videoThumbs.putIfAbsent(path, () async {
        try {
          return await channel.invokeMethod<Uint8List>('videoThumb', {'path': path});
        } catch (_) {
          return null;
        }
      });

  Widget _thumb(Found f) {
    const size = 52.0;
    final ic = iconFor(FEntry(f.name, f.path, false, f.size, f.mtime));
    final mark = Px(ic.icon, color: ic.color, size: 30);
    final kind = kindOf(f.name);
    Widget inner = mark;
    if (kind == 'image') {
      inner = Image.file(File(f.path),
          width: size, height: size, fit: BoxFit.cover, cacheWidth: 130, errorBuilder: (c, e, s) => mark);
    } else if (kind == 'video') {
      inner = FutureBuilder<Uint8List?>(
        future: _videoThumb(f.path),
        builder: (c, s) => s.data == null
            ? mark
            : Image.memory(s.data!, width: size, height: size, fit: BoxFit.cover, gaplessPlayback: true),
      );
    }
    return GestureDetector(
      onTap: _deleting ? null : () => _preview(f),
      child: Container(
        width: size,
        height: size,
        margin: const EdgeInsets.only(right: 10),
        alignment: Alignment.center,
        decoration: bevel(color: const Color(0xFF555555)),
        child: inner,
      ),
    );
  }

  List<Found> get _items => _tab == _appsTab ? const [] : (_res[_tab] ?? const []);

  void _selectAll(bool on) {
    setState(() {
      if (_tab == _dup && on) {
        // グループごとにいちばん古いものを残して、他を選ぶ
        final seen = <int>{};
        for (final f in _items) {
          f.checked = !seen.add(f.group);
        }
      } else {
        for (final f in _items) {
          f.checked = on;
        }
      }
    });
  }

  Future<void> _delete() async {
    final sel = [for (final f in _items) if (f.checked) f];
    if (sel.isEmpty) {
      pcToast(context, '選ばれていません');
      return;
    }
    final size = sel.fold<int>(0, (a, f) => a + f.size);
    final sb = StringBuffer('${sel.length}件・${fmtSize(size)} を削除します。\n元に戻せません。\n');
    if (_tab == _dup) {
      final keep = {for (final f in _items) if (!f.checked) f.group};
      final wipe = {for (final f in sel) if (!keep.contains(f.group)) f.group};
      if (wipe.isNotEmpty) sb.write('\n※注意: グループ ${wipe.join(',')} は1つも残りません！\n');
    }
    sb.write('\n');
    for (final f in sel.take(12)) {
      sb.write('・${f.title ?? f.name}\n');
    }
    if (sel.length > 12) sb.write('…ほか ${sel.length - 12}件\n');
    final ok = await pcConfirm(context, '削除の確認', sb.toString(), ok: '削除する', danger: true);
    if (!ok || !mounted) return;
    setState(() {
      _deleting = true;
      _status = '削除しています…';
    });
    var gone = <String>{};
    try {
      gone = (await compute(deleteFound, [for (final f in sel) <Object>[f.path, f.isDir, f.emptyDir]])).toSet();
    } catch (_) {}
    if (gone.isNotEmpty) {
      Changes.bump(this);
      try {
        await channel.invokeMethod('mediaScan', {'paths': gone.toList()});
      } catch (_) {}
    }
    if (!mounted) return;
    final freed = sel.where((f) => gone.contains(f.path)).fold<int>(0, (a, f) => a + f.size);
    final ng = sel.length - gone.length;
    setState(() {
      // 消したもの（消したフォルダの中のものも）を全部の一覧から外す
      bool removed(Found f) => gone.contains(f.path) || gone.any((g) => f.path.startsWith('$g/'));
      for (final l in _res) {
        l?.removeWhere(removed);
      }
      final d = _res[_dup];
      if (d != null) {
        final n = <int, int>{};
        for (final f in d) {
          n[f.group] = (n[f.group] ?? 0) + 1;
        }
        d.removeWhere((f) => n[f.group]! < 2); // 1つだけになった組は外す
      }
      _deleting = false;
      _status = '${gone.length}件・${fmtSize(freed)} を削除しました。${ng > 0 ? '（$ng件は消せませんでした）' : ''}';
    });
    unawaited(_storage());
  }

  Future<void> _appMenu(_App a) async {
    final r = await pcPick<String>(context, a.label,
        const [MapEntry('アンインストール', 'uninstall'), MapEntry('アプリ情報（キャッシュ削除など）', 'appInfo')]);
    if (r == null) return;
    final res = await channel.invokeMethod(r, {'pkg': a.pkg});
    if (res != 'ok' && mounted) pcToast(context, '開けませんでした: $res');
  }

  void _detail(Found f) {
    pcAlert(context, f.title ?? f.name,
        '${f.note}\n\n場所: ${f.path}\n大きさ: ${fmtSize(f.size)}${f.mtime > 0 ? '\n更新: ${fmtDate(f.mtime)}' : ''}');
  }

  Widget _tabButton(int i) {
    final on = i == _tab;
    String sub;
    if (i == _appsTab) {
      sub = _apps == null ? '一覧' : '${_apps!.length}個';
    } else {
      final l = _res[i];
      sub = l == null ? (_scanning ? '調査中' : '—') : '${l.length}件 ${fmtSize(l.fold<int>(0, (a, f) => a + f.size))}';
    }
    return InkWell(
      onTap: _deleting
          ? null
          : () {
              setState(() => _tab = i);
              if (_scroll.hasClients) _scroll.jumpTo(0);
              if (i == _appsTab && _apps == null) _loadApps();
            },
      child: Container(
        margin: const EdgeInsets.only(right: 4),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        constraints: const BoxConstraints(minHeight: 46),
        decoration: BoxDecoration(color: on ? kCyan : kBg, border: Border.all(color: on ? kCyan : kLine, width: 2)),
        child: Column(
          children: [
            Text(_labels[i], style: TextStyle(color: on ? kBg : kTxt, fontSize: 14, fontWeight: FontWeight.bold)),
            Text(sub, style: TextStyle(color: on ? kBg : kMut, fontSize: 11)),
          ],
        ),
      ),
    );
  }

  Widget _row({bool? checked, Uint8List? icon, Widget? leading, required String title, required String note,
      required VoidCallback onTap, VoidCallback? onLongPress}) {
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
        decoration: BoxDecoration(
            color: checked == true ? kSel : null, border: const Border(bottom: BorderSide(color: Color(0xFF333333)))),
        child: Row(
          children: [
            if (checked != null)
              Container(
                width: 24,
                height: 24,
                margin: const EdgeInsets.only(right: 10),
                alignment: Alignment.center,
                decoration: BoxDecoration(border: Border.all(color: checked ? kYellow : kLine, width: 2)),
                child: checked ? const Px('check', color: kYellow, size: 16) : null,
              ),
            if (leading != null) leading,
            if (icon != null)
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: Image.memory(icon, width: 36, height: 36, gaplessPlayback: true),
              ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, maxLines: 2, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: kTxt, fontSize: 14, fontWeight: FontWeight.bold)),
                  Text(note, maxLines: 3, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: kMut, fontSize: 12)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _list() {
    if (_tab == _appsTab) {
      final apps = _apps ?? const <_App>[];
      return ListView.builder(
        controller: _scroll,
        itemCount: apps.length,
        itemBuilder: (_, i) {
          final a = apps[i];
          final used = a.lastUsed > 0 ? '最後に使った日 ${_day(a.lastUsed)}' : (_usage ? '1年以上使っていない' : '');
          return _row(
            icon: a.icon,
            title: a.size > 0 ? '${a.label}　${fmtSize(a.size)}' : a.label,
            note: '${[_ver(a.version), '入れた日 ${_day(a.installed)}', used].where((s) => s.isNotEmpty).join('・')}\n${a.pkg}',
            onTap: () => _appMenu(a),
          );
        },
      );
    }
    final items = _items;
    if (items.isEmpty) {
      return Center(
          child: Text(_res[_tab] == null ? (_scanning ? '調べています…' : '未スキャン') : 'ありません',
              style: const TextStyle(color: kMut, fontSize: 14)));
    }
    return ListView.builder(
      controller: _scroll,
      itemCount: items.length,
      itemBuilder: (_, i) {
        final f = items[i];
        final title = f.title ?? (f.emptyDir ? '${f.name}/' : f.name);
        final byKind = _tab >= _kindTab;
        return _row(
          checked: f.checked,
          icon: f.icon,
          leading: byKind ? _thumb(f) : null,
          title: f.emptyDir ? title : '$title　${fmtSize(f.size)}',
          note: byKind ? '${_day(f.mtime)}\n${f.note}' : f.note,
          onTap: () {
            if (!_deleting) setState(() => f.checked = !f.checked);
          },
          onLongPress: () => _detail(f),
        );
      },
    );
  }

  Widget _bottom() {
    if (_tab == _appsTab) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(_loadingApps ? 'アプリを調べています…' : 'タップでアンインストール／アプリ情報',
              style: const TextStyle(color: kTxt, fontSize: 13)),
          if (_apps != null && !_usage) ...[
            const SizedBox(height: 6),
            PcBtn('容量と最後に使った日を出す（許可）', bg: kYellow, onTap: () => channel.invokeMethod('usageSettings')),
          ],
        ],
      );
    }
    final sel = _items.where((f) => f.checked);
    // 調べ終わるまで（中止するまで）は消さない
    final ready = !_deleting && !_scanning;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                  '選択中 ${sel.length}件・${fmtSize(sel.fold<int>(0, (a, f) => a + f.size))}\n'
                  '${_tab >= _kindTab ? '絵をタップで中身・長押しで詳細' : '長押しで詳細'}',
                  style: const TextStyle(color: kTxt, fontSize: 13)),
            ),
            if (_tab >= _kindTab) PcBtn(_sorts[_sort], width: 100, onTap: ready ? _pickSort : null),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(child: PcBtn(_tab == _dup ? '1つ残し' : '全選択', onTap: ready ? () => _selectAll(true) : null)),
            const SizedBox(width: 6),
            Expanded(child: PcBtn('全解除', onTap: ready ? () => _selectAll(false) : null)),
            const SizedBox(width: 6),
            Expanded(child: PcBtn('削除', bg: kRed, onTap: ready && sel.isNotEmpty ? _delete : null)),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_deleting,
      child: Scaffold(
        backgroundColor: kBg,
        body: SafeArea(
          child: Column(
            children: [
              PcBar(
                leading: BarIcon('arrow_back', onTap: _deleting ? null : () => Navigator.pop(context)),
                title: const Text('掃除'),
                actions: [
                  if (_scanning)
                    BarIcon('close', onTap: _cancel)
                  else
                    BarIcon('refresh', onTap: _deleting ? null : _scan),
                ],
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('空き ${fmtSize(_free)} / ${fmtSize(_total)}', style: const TextStyle(color: kCyan, fontSize: 14)),
                    Text(_status, maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: kMut, fontSize: 12)),
                    const SizedBox(height: 6),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(children: [for (var i = 0; i < _kindTab; i++) _tabButton(i)]),
                    ),
                    const SizedBox(height: 4),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(children: [for (var i = _kindTab; i < _labels.length; i++) _tabButton(i)]),
                    ),
                  ],
                ),
              ),
              Expanded(child: _list()),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: const BoxDecoration(border: Border(top: BorderSide(color: kLine, width: 2))),
                child: _bottom(),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
