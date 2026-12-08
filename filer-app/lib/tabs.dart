import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'browser.dart';
import 'find.dart';
import 'fs.dart';
import 'ops.dart';
import 'scan.dart';
import 'ui.dart';

const int kMaxTabs = 8;

/// 1つのタブ（開いている場所と、ピン留めかどうか）
class TabSpec {
  TabSpec({
    required this.id,
    required this.fs,
    required this.title,
    required this.path,
    required this.root,
    required this.key,
    this.loader,
    this.grid = false,
    this.folders = false,
    this.pinned = false,
    this.pinPath = '',
  });
  final int id;
  final Fs fs;
  final String title;
  String path;
  final String root;
  final String key;
  final Future<List<FEntry>> Function()? loader;
  final bool grid;
  final bool folders; // 最初にフォルダごとにまとめて出す
  bool pinned;
  String pinPath;

  bool get flat => loader != null;

  // ピン留めのタブは、中で移動しても固定したフォルダの名前のまま
  String get label {
    if (flat) return title;
    final p = pinned ? pinPath : path;
    if (fs.isServer && p.isEmpty) return fs.label;
    final f = fs;
    if (f is ServerFs) {
      for (final r in f.roots) {
        if (r.path == p) return r.name;
      }
    }
    if (!fs.isServer && p == Cfg.rootOf(p)) return Cfg.rootName(p);
    return fs.basename(p);
  }

  String get icon {
    if (pinned) return 'push_pin';
    if (fs.isServer) return fs.id == 'B' ? 'phone' : 'dns';
    return flat ? 'view_list' : 'folder';
  }
}

/// 開いているタブの一覧（ホームに戻っても残る）。ピン留めは覚えておく
class TabsModel extends ChangeNotifier {
  TabsModel._();
  static final TabsModel i = TabsModel._();

  final List<TabSpec> tabs = <TabSpec>[];
  int active = 0;
  int _nid = 1;

  void touch() => notifyListeners();

  Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final s = p.getString('pins');
      if (s == null) return;
      for (final m in (jsonDecode(s) as List)) {
        final mm = m as Map;
        final server = mm['s'] == true;
        final fs = mm['b'] == true ? subFs : (server ? serverFs : localFs);
        final path = '${mm['p']}';
        tabs.add(TabSpec(
          id: _nid++,
          fs: fs,
          title: '${mm['t'] ?? ''}',
          path: path,
          root: server ? '' : Cfg.rootOf(path),
          key: 'pin:${fs.id}:$path',
          pinned: true,
          pinPath: path,
        ));
      }
    } catch (_) {}
  }

  Future<void> _savePins() async {
    try {
      final p = await SharedPreferences.getInstance();
      final l = [
        for (final t in tabs)
          if (t.pinned) {'s': t.fs.isServer, 'b': t.fs.id == 'B', 'p': t.pinPath, 't': t.label}
      ];
      await p.setString('pins', jsonEncode(l));
    } catch (_) {}
  }

  List<TabSpec> get pinnedTabs => [
        for (final t in tabs)
          if (t.pinned) t
      ];

  int _indexOf(bool Function(TabSpec) f) {
    for (var n = 0; n < tabs.length; n++) {
      if (f(tabs[n])) return n;
    }
    return -1;
  }

  /// フォルダを開く（同じ場所のタブがあればそれに切り替える）
  void openPath(Fs fs, String title, String path, String root) {
    final k = '${fs.id}:$path';
    var n = _indexOf((t) => !t.flat && identical(t.fs, fs) && (t.key == k || (t.pinned && t.pinPath == path)));
    if (n < 0) {
      if (tabs.length >= kMaxTabs) {
        n = active.clamp(0, tabs.length - 1);
      } else {
        tabs.add(TabSpec(id: _nid++, fs: fs, title: title, path: path, root: root, key: k));
        n = tabs.length - 1;
      }
    }
    active = n;
    notifyListeners();
  }

  /// 画像・動画などの一覧を開く
  void openFlat(String title, String catKey, {bool grid = false}) {
    final k = 'cat:$catKey';
    var n = _indexOf((t) => t.key == k);
    if (n < 0) {
      if (tabs.length >= kMaxTabs) {
        n = active.clamp(0, tabs.length - 1);
      } else {
        tabs.add(TabSpec(
          id: _nid++,
          fs: localFs,
          title: title,
          path: '',
          root: '',
          key: k,
          grid: grid,
          folders: catKey != 'recent',
          loader: () async {
            if (!Scan.i.ready && !Scan.i.scanning) Scan.i.run();
            await Scan.i.whenReady();
            return Scan.i.listOf(catKey);
          },
        ));
        n = tabs.length - 1;
      }
    }
    active = n;
    notifyListeners();
  }

  /// 端末内を名前で検索した結果を開く
  void openSearch(String query) {
    final k = 'find:$query';
    var n = _indexOf((t) => t.key == k);
    if (n < 0) {
      final spec = TabSpec(
          id: _nid++, fs: localFs, title: '検索: $query', path: '', root: '', key: k, loader: () => findByName(query));
      final old = tabs.length >= kMaxTabs ? tabs.lastIndexWhere((t) => !t.pinned) : -1;
      if (old >= 0) {
        n = old;
        tabs[n] = spec;
      } else {
        tabs.add(spec);
        n = tabs.length - 1;
      }
    }
    active = n;
    notifyListeners();
  }

  /// 今のフォルダを新しいタブにも開く
  void duplicate(TabSpec t) {
    if (tabs.length >= kMaxTabs) return;
    final id = _nid++;
    tabs.add(TabSpec(id: id, fs: t.fs, title: t.title, path: t.path, root: t.root, key: 'dup$id'));
    active = tabs.length - 1;
    notifyListeners();
  }

  void close(int n) {
    if (n < 0 || n >= tabs.length) return;
    tabs.removeAt(n);
    if (n < active) active--;
    if (active >= tabs.length) active = tabs.length - 1;
    if (active < 0) active = 0;
    notifyListeners();
  }

  void activate(TabSpec t) {
    final n = tabs.indexOf(t);
    if (n >= 0) {
      active = n;
      notifyListeners();
    }
  }

  void togglePin(TabSpec t) {
    if (t.pinned) {
      t.pinned = false;
    } else {
      t.pinned = true;
      t.pinPath = t.path;
    }
    _savePins();
    notifyListeners();
  }
}

/// タブを並べて、今のタブの中身を出す画面
class TabsPage extends StatefulWidget {
  const TabsPage({super.key});
  @override
  State<TabsPage> createState() => _TabsPageState();
}

class _TabsPageState extends State<TabsPage> {
  final TabsModel m = TabsModel.i;

  @override
  void initState() {
    super.initState();
    m.addListener(_on);
  }

  @override
  void dispose() {
    m.removeListener(_on);
    super.dispose();
  }

  void _on() {
    if (!mounted) return;
    if (m.tabs.isEmpty) {
      Navigator.pop(context, Changes.dirty);
      return;
    }
    setState(() {});
  }

  Future<void> _newTab() async {
    if (m.tabs.length >= kMaxTabs) {
      pcToast(context, 'タブは$kMaxTabs個までです');
      return;
    }
    final cur = m.tabs[m.active.clamp(0, m.tabs.length - 1)];
    final items = <MapEntry<String, String>>[];
    if (!cur.flat) items.add(const MapEntry('今のフォルダを複製', 'dup'));
    items.add(const MapEntry('メインストレージ', 'main'));
    items.add(const MapEntry('ダウンロード', 'dl'));
    for (final v in Cfg.volumes) {
      items.add(MapEntry(v.name, 'vol:${v.path}'));
    }
    items.add(const MapEntry('サーバー', 'srv'));
    if (Cfg.subHost.isNotEmpty) items.add(const MapEntry('サブ機', 'sub'));
    final r = await pcPick<String>(context, '新しいタブ', items);
    if (r == null) return;
    if (r.startsWith('vol:')) {
      final path = r.substring(4);
      m.duplicate(TabSpec(id: 0, fs: localFs, title: Cfg.rootName(path), path: path, root: path, key: ''));
      return;
    }
    switch (r) {
      case 'dup':
        m.duplicate(cur);
        break;
      case 'main':
        m.duplicate(TabSpec(id: 0, fs: localFs, title: 'メイン', path: Cfg.root, root: Cfg.root, key: ''));
        break;
      case 'dl':
        m.duplicate(TabSpec(id: 0, fs: localFs, title: 'ダウンロード', path: '${Cfg.root}/Download', root: Cfg.root, key: ''));
        break;
      case 'sub':
        m.duplicate(TabSpec(id: 0, fs: subFs, title: 'サブ機', path: '', root: '', key: ''));
        break;
      case 'srv':
        m.duplicate(TabSpec(id: 0, fs: serverFs, title: 'サーバー', path: '', root: '', key: ''));
        break;
    }
  }

  Widget _chip(int i) {
    final t = m.tabs[i];
    final on = i == m.active;
    final fg = on ? Colors.black : kTxt;
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: Material(
        color: on ? kCyan : kBg,
        child: InkWell(
          onTap: () {
            m.active = i;
            m.touch();
          },
          child: Container(
            constraints: const BoxConstraints(maxWidth: 170, minWidth: 64),
            padding: EdgeInsets.only(left: 8, right: t.pinned ? 8 : 0),
            decoration: BoxDecoration(border: Border.all(color: on ? kCyan : kLine, width: 2)),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Px(t.icon, size: 18, color: t.pinned ? (on ? const Color(0xFFC00018) : kYellow) : fg),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(t.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: fg, fontSize: 14, fontWeight: FontWeight.bold)),
                ),
                if (!t.pinned)
                  InkWell(
                    onTap: () => m.close(i),
                    child: SizedBox(width: 36, height: 40, child: Px('close', size: 18, color: fg)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _strip() {
    return Container(
      height: 52,
      decoration: const BoxDecoration(color: kBg, border: Border(bottom: BorderSide(color: kLine, width: 2))),
      padding: const EdgeInsets.symmetric(vertical: 3, horizontal: 4),
      child: Row(
        children: [
          // ホームへ戻る（タブは開いたまま残る）
          InkWell(
            onTap: () => Navigator.pop(context, Changes.dirty),
            child: Container(
              width: 48,
              alignment: Alignment.center,
              decoration: BoxDecoration(border: Border.all(color: kYellow, width: 2)),
              child: const Px('home', size: 24, color: kYellow),
            ),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [for (var i = 0; i < m.tabs.length; i++) _chip(i)],
            ),
          ),
          const SizedBox(width: 4),
          SizedBox(width: 48, child: PcBtn('＋', onTap: _newTab, fontSize: 20)),
        ],
      ),
    );
  }

  Widget _page(TabSpec t, bool act) {
    return BrowserPage(
      key: ValueKey<int>(t.id),
      fs: t.fs,
      title: t.title,
      startPath: t.path,
      rootPath: t.root,
      loader: t.loader,
      grid: t.grid,
      folders: t.folders,
      embedded: true,
      active: act,
      pinned: t.pinned,
      onPin: t.flat ? null : () => m.togglePin(t),
      onOpenDir: (e) {
        if (m.tabs.length >= kMaxTabs) {
          pcToast(context, 'タブは$kMaxTabs個までです。どれか閉じてください');
          return;
        }
        m.openPath(t.fs, e.name, e.path, Cfg.rootOf(e.path));
      },
      onPath: (p) {
        t.path = p;
        m.touch();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (m.tabs.isEmpty) return const Scaffold(backgroundColor: kBg);
    final act = m.active.clamp(0, m.tabs.length - 1);
    return Scaffold(
      backgroundColor: kBg,
      body: SafeArea(
        child: Column(
          children: [
            _strip(),
            Expanded(
              child: IndexedStack(
                index: act,
                children: [
                  for (var i = 0; i < m.tabs.length; i++) _page(m.tabs[i], i == act),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
