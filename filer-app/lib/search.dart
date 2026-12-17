import 'package:flutter/material.dart';

import 'browser.dart';
import 'find.dart';
import 'fs.dart';
import 'tabs.dart';
import 'thumbs.dart';
import 'ui.dart';

const _kinds = <MapEntry<String, String>>[
  MapEntry('すべて', ''),
  MapEntry('画像', 'image'),
  MapEntry('動画', 'video'),
  MapEntry('音楽', 'audio'),
  MapEntry('文書', 'doc'),
  MapEntry('圧縮', 'zip'),
  MapEntry('APK', 'apk'),
];

/// 1つの場所の探し中・結果
class _Hit {
  _Hit(this.name, this.fs);
  final String name;
  final Fs fs;
  List<FEntry> found = <FEntry>[];
  bool busy = true;
  bool more = false;
  String? err;
  bool open = true;
}

/// 端末・サーバー・サブ機・ドライブをまとめて探す
class SearchPage extends StatefulWidget {
  const SearchPage({super.key});
  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final TextEditingController _qc = TextEditingController();
  String _kind = '';
  final Map<String, bool> _use = {'local': true, 'server': true, 'gdrive': false, 'sub': false};
  List<_Hit> _hits = <_Hit>[];
  int _run = 0; // 新しく探し始めたら、前の結果は捨てる

  @override
  void dispose() {
    _run++;
    _qc.dispose();
    super.dispose();
  }

  Future<void> _go() async {
    final q = _qc.text.trim();
    if (q.isEmpty && _kind.isEmpty) {
      pcToast(context, '言葉を入れるか、種類を選んでください');
      return;
    }
    FocusScope.of(context).unfocus();
    final run = ++_run;
    bool stale() => run != _run || !mounted;
    final hits = <_Hit>[];
    final jobs = <Future<void> Function()>[];

    void add(String name, Fs fs, Future<void> Function(_Hit h) work) {
      final h = _Hit(name, fs);
      hits.add(h);
      jobs.add(() async {
        try {
          await work(h);
        } catch (e) {
          h.err = '$e';
        }
        if (stale()) return;
        setState(() => h.busy = false);
      });
    }

    Future<void> walk(_Hit h, List<String> roots) async {
      h.more = await walkFind(h.fs, roots, q, _kind, stop: stale, onFound: (l) {
        if (!stale()) setState(() => h.found = l);
      });
    }

    if (_use['local']!) {
      add('端末', localFs, (h) => walk(h, [Cfg.root, for (final v in Cfg.volumes) v.path]));
    }
    for (final place in ['server', 'gdrive']) {
      if (!_use[place]!) continue;
      add(place == 'server' ? 'サーバー' : gdriveName, serverFs, (h) async {
        if (serverFs.roots.isEmpty) await serverFs.loadRoots();
        final (l, more) = await serverFs.search(q, _kind, place);
        h.found = l;
        h.more = more;
      });
    }
    if (_use['sub']! && Cfg.subHost.isNotEmpty) {
      add('サブ機', subFs, (h) async {
        final roots = await subFs.loadRoots();
        await walk(h, [for (final r in roots) r.path]);
      });
    }
    setState(() => _hits = hits);
    await Future.wait([for (final j in jobs) j()]);
  }

  Future<void> _open(_Hit h, FEntry e) async {
    final m = TabsModel.i;
    if (e.isDir) {
      m.openPath(h.fs, e.name, e.path, h.fs.isServer ? '' : Cfg.rootOf(e.path));
    } else {
      m.reveal(h.fs, e.path);
    }
    await Navigator.push(context, MaterialPageRoute<bool>(builder: (_) => const TabsPage()));
  }

  Widget _chip(String label, bool on, VoidCallback onTap) => InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
          child: Text(on ? '[*$label]' : '[ $label]', style: TextStyle(color: on ? kPrompt : kMut, fontSize: 14)),
        ),
      );

  Widget _head(_Hit h) => InkWell(
        onTap: () => setState(() => h.open = !h.open),
        child: Container(
          color: const Color(0xFF161616),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          child: Text(
              '${h.open ? '▼' : '▶'} ${h.name}  ${h.busy ? '探しています… ' : ''}${h.found.length}件${h.more ? '（途中まで）' : ''}',
              style: const TextStyle(color: kPrompt, fontSize: 14)),
        ),
      );

  Widget _row(_Hit h, FEntry e) {
    final icon = Px(iconFor(e).icon, color: iconFor(e).color, size: 24);
    return InkWell(
      onTap: () => _open(h, e),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Row(
          children: [
            SizedBox(width: 44, height: 44, child: thumbImage(h.fs, e, cache: 120, fallback: Center(child: icon))),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(e.isDir ? '${e.name}/' : e.name,
                      maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: e.isDir ? kDirBlue : kTxt, fontSize: 15)),
                  Text('${e.isDir ? '' : '${fmtSize(e.size)}  '}${h.fs.parent(e.path)}',
                      maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kMut, fontSize: 11)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final rows = <Object>[];
    for (final h in _hits) {
      rows.add(h);
      if (!h.open) continue;
      if (h.err != null) rows.add(h.err!);
      rows.addAll([for (final e in h.found) MapEntry(h, e)]);
    }
    return Scaffold(
      backgroundColor: kBg,
      body: SafeArea(
        child: Column(
          children: [
            PcBar(leading: BarIcon('arrow_back', onTap: () => Navigator.pop(context)), title: const Text('find')),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 2, 6, 0),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _qc,
                      autofocus: true,
                      textInputAction: TextInputAction.search,
                      onSubmitted: (_) => _go(),
                      style: const TextStyle(color: kTxt, fontSize: 16, fontFamily: kMono),
                      cursorColor: kPrompt,
                      decoration: const InputDecoration(
                        hintText: 'ファイル名の一部',
                        hintStyle: TextStyle(color: kMut),
                        enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: kRule)),
                        focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: kPrompt)),
                      ),
                    ),
                  ),
                  PcBtn('探す', bg: kYellow, onTap: _go),
                ],
              ),
            ),
            Wrap(children: [
              for (final k in _kinds) _chip(k.key, _kind == k.value, () => setState(() => _kind = k.value)),
            ]),
            Container(
              width: double.infinity,
              decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: kRule))),
              child: Wrap(children: [
                for (final p in [
                  const MapEntry('端末', 'local'),
                  const MapEntry('サーバー', 'server'),
                  const MapEntry('ドライブ', 'gdrive'),
                  if (Cfg.subHost.isNotEmpty) const MapEntry('サブ機', 'sub'),
                ])
                  _chip(p.key, _use[p.value]!, () => setState(() => _use[p.value] = !_use[p.value]!)),
              ]),
            ),
            Expanded(
              child: ListView.builder(
                itemCount: rows.length,
                itemBuilder: (c, i) {
                  final r = rows[i];
                  if (r is _Hit) return _head(r);
                  if (r is String) {
                    return Padding(
                        padding: const EdgeInsets.all(10),
                        child: Text(r, style: const TextStyle(color: kRed, fontSize: 13)));
                  }
                  final m = r as MapEntry<_Hit, FEntry>;
                  return _row(m.key, m.value);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
