import 'dart:math' as math;
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'browser.dart';
import 'fs.dart';
import 'ops.dart';
import 'pc98/diskfs.dart';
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
  String? mark; // 色を付けて見せるもの
  int parent = 0; // このタブを開いたタブの id（ツリー表示用。0 は親なし）
  int markSerial = 0;

  bool get flat => loader != null;

  // ピン留めのタブは、中で移動しても固定したフォルダの名前のまま
  String get label {
    if (flat) return title;
    final disk = fs;
    if (disk is DiskFs) {
      return path == '/' || path.isEmpty ? '${disk.modified ? '＊' : ''}${disk.title}' : disk.basename(path);
    }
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
    if (fs.isDisk) return 'sd_storage';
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
  bool split = false; // 上下分割
  final List<int> panes = <int>[0, 0]; // 上・下に出すタブの id
  int focus = 0;

  /// 分割中は、今のタブ（active）が必ずどちらかの側に出るようにそろえる
  void syncPanes() {
    if (!split || tabs.isEmpty) return;
    final act = tabs[active.clamp(0, tabs.length - 1)].id;
    if (act != panes[focus]) {
      if (act == panes[1 - focus]) {
        focus = 1 - focus;
      } else {
        panes[focus] = act;
      }
    }
    final other = 1 - focus;
    if (panes[other] == panes[focus] || !tabs.any((t) => t.id == panes[other])) {
      for (final t in tabs) {
        if (t.id != panes[focus]) panes[other] = t.id;
      }
    }
    if (!tabs.any((t) => t.id != act)) split = false;
  }

  void toggleSplit() {
    if (split) {
      split = false;
    } else {
      final cur = tabs[active.clamp(0, tabs.length - 1)];
      if (tabs.length < 2) {
        // 1つしか開いていなければ、反対側はメインストレージ
        openPath(localFs, 'メイン', Cfg.root, Cfg.root);
        if (tabs.length < 2) duplicate(cur);
        active = tabs.indexOf(cur);
      }
      split = true;
      focus = 0;
      panes[0] = cur.id;
      panes[1] = 0;
    }
    notifyListeners();
  }

  /// フォルダを開いて、path のものに色を付けて見せる
  void reveal(Fs fs, String path) {
    final dir = fs.parent(path);
    openPath(fs, fs.basename(dir), dir, fs.isServer ? '' : Cfg.rootOf(path));
    final t = tabs[active];
    t.path = dir;
    t.mark = path;
    t.markSerial++;
    notifyListeners();
  }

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
  void openPath(Fs fs, String title, String path, String root, {int parent = 0}) {
    final k = '${fs.id}:$path';
    var n = _indexOf((t) => !t.flat && identical(t.fs, fs) && (t.key == k || (t.pinned && t.pinPath == path)));
    if (n < 0) {
      if (tabs.length >= kMaxTabs) {
        n = active.clamp(0, tabs.length - 1);
      } else {
        tabs.add(TabSpec(id: _nid++, fs: fs, title: title, path: path, root: root, key: k)..parent = parent);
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

  /// 今のフォルダを新しいタブにも開く
  void duplicate(TabSpec t) {
    if (tabs.length >= kMaxTabs) return;
    final id = _nid++;
    tabs.add(TabSpec(id: id, fs: t.fs, title: t.title, path: t.path, root: t.root, key: 'dup$id')..parent = t.id);
    active = tabs.length - 1;
    notifyListeners();
  }

  void close(int n) {
    if (n < 0 || n >= tabs.length) return;
    final gone = tabs.removeAt(n);
    // ディスクイメージは、ほかのタブでも使っていなければメモリから外す
    final f = gone.fs;
    if (f is DiskFs && !tabs.any((x) => identical(x.fs, f))) f.release();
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
  final GlobalKey<ScaffoldState> _sk = GlobalKey<ScaffoldState>();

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
    final fg = on ? kPrompt : kMut;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Material(
        color: kBg,
        child: InkWell(
          onTap: () {
            m.active = i;
            m.touch();
          },
          child: Container(
            constraints: BoxConstraints(maxWidth: on ? 340 : 220, minWidth: 96),
            padding: EdgeInsets.only(left: 12, right: t.pinned ? 12 : 0),
            decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: on ? kPrompt : Colors.transparent, width: 3))),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Px(t.icon, size: 18, color: t.pinned ? kYellow : fg),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(t.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: fg, fontSize: 15, fontWeight: FontWeight.bold)),
                ),
                if (!t.pinned)
                  InkWell(
                    onTap: () => _closeTab(i),
                    child: SizedBox(width: 44, height: 48, child: Px('close', size: 18, color: fg)),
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
      height: 60,
      decoration: const BoxDecoration(color: kBg, border: Border(bottom: BorderSide(color: kLine, width: 2))),
      padding: const EdgeInsets.symmetric(vertical: 3, horizontal: 4),
      child: Row(
        children: [
          // ホームへ戻る（タブは開いたまま残る）
          InkWell(
            onTap: () => Navigator.pop(context, Changes.dirty),
            child: const SizedBox(width: 44, child: Center(child: Px('home', size: 24, color: kYellow))),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [for (var i = 0; i < m.tabs.length; i++) _chip(i)],
            ),
          ),
          SizedBox(
              width: 52,
              child: PcBtn('☰${m.tabs.length}', width: 52, onTap: () => _sk.currentState?.openDrawer(), fontSize: 16)),
          SizedBox(
              width: 44,
              child: PcBtn(m.split ? '▣' : '⊟', width: 44, bg: m.split ? kYellow : kBtn, onTap: m.toggleSplit, fontSize: 19)),
          SizedBox(width: 40, child: PcBtn('＋', width: 40, onTap: _newTab, fontSize: 19)),
        ],
      ),
    );
  }

  /// 親子の順（親のすぐ下に子）に並べた (タブ番号, 深さ)
  List<MapEntry<int, int>> _treeOrder() {
    final ids = {for (final t in m.tabs) t.id};
    final out = <MapEntry<int, int>>[];
    final seen = <int>{};
    void walk(int idx, int depth) {
      if (!seen.add(idx)) return;
      out.add(MapEntry(idx, depth));
      final id = m.tabs[idx].id;
      for (var i = 0; i < m.tabs.length; i++) {
        if (m.tabs[i].parent == id) walk(i, math.min(depth + 1, 5));
      }
    }

    for (var i = 0; i < m.tabs.length; i++) {
      final pr = m.tabs[i].parent;
      if (pr == 0 || !ids.contains(pr)) walk(i, 0);
    }
    for (var i = 0; i < m.tabs.length; i++) {
      walk(i, 0); // 親子が輪になっていても取りこぼさない
    }
    return out;
  }

  /// 横から引き出すタブ一覧（ツリー）
  Widget _drawer() {
    final w = math.min(MediaQuery.of(context).size.width * 0.86, 420.0);
    final order = _treeOrder();
    return Drawer(
      width: w,
      backgroundColor: kBg,
      shape: const RoundedRectangleBorder(),
      child: SafeArea(
        child: Column(
          children: [
            Container(
              height: 52,
              padding: const EdgeInsets.only(left: 14),
              decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: kLine, width: 2))),
              child: Row(
                children: [
                  Expanded(
                      child: Text('タブ ${m.tabs.length}/$kMaxTabs',
                          style: const TextStyle(color: kYellow, fontSize: 16, fontWeight: FontWeight.bold))),
                  SizedBox(width: 44, child: PcBtn(m.split ? '▣' : '⊟', width: 44, bg: m.split ? kYellow : kBtn, onTap: m.toggleSplit, fontSize: 19)),
                  SizedBox(
                      width: 44,
                      child: PcBtn('＋', width: 44, onTap: () {
                        Navigator.pop(context);
                        _newTab();
                      }, fontSize: 19)),
                  const SizedBox(width: 6),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                children: [
                  for (final e in order) _row(e.key, e.value),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(int i, int depth) {
    final t = m.tabs[i];
    final on = i == m.active;
    final fg = on ? kPrompt : kMut;
    final sub = t.flat ? '' : (t.fs.isDisk ? '' : t.path);
    return InkWell(
      onTap: () {
        m.active = i;
        m.touch();
        Navigator.pop(context);
      },
      child: Container(
        constraints: const BoxConstraints(minHeight: 56),
        padding: EdgeInsets.only(left: 10.0 + depth * 18),
        decoration: BoxDecoration(
            color: on ? kBtn : null,
            border: Border(left: BorderSide(color: on ? kPrompt : Colors.transparent, width: 4))),
        child: Row(
          children: [
            if (depth > 0) Padding(padding: const EdgeInsets.only(right: 4), child: Text('└', style: TextStyle(color: kMut, fontSize: 14))),
            Px(t.icon, size: 20, color: t.pinned ? kYellow : fg),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(t.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: fg, fontSize: 16, fontWeight: FontWeight.bold)),
                  if (sub.isNotEmpty)
                    Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kMut, fontSize: 11)),
                ],
              ),
            ),
            if (!t.pinned)
              InkWell(
                onTap: () => _closeTab(i),
                child: SizedBox(width: 52, height: 56, child: Px('close', size: 18, color: fg)),
              ),
          ],
        ),
      ),
    );
  }

  /// タブを閉じる。ディスクイメージに未保存の変更があれば先に聞く
  Future<void> _closeTab(int i) async {
    if (i < 0 || i >= m.tabs.length) return;
    final f = m.tabs[i].fs;
    if (f is DiskFs && f.modified && !m.tabs.asMap().entries.any((x) => x.key != i && identical(x.value.fs, f))) {
      final ok = await pcConfirm(context, '保存していません', '「${f.title}」の変更を保存せずに閉じますか？', ok: '捨てて閉じる', danger: true);
      if (!ok || !mounted) return;
    }
    if (i < m.tabs.length) m.close(i);
  }

  /// 分割の反対側にあるフォルダ
  SendTarget? _targetOf(int id) {
    for (final t in m.tabs) {
      if (t.id != id) continue;
      if (t.flat || (t.fs.isServer && t.path.isEmpty)) return null;
      return SendTarget(t.fs, t.path);
    }
    return null;
  }

  Widget _page(TabSpec t, bool act, {int? pane}) {
    return BrowserPage(
      compact: pane != null,
      mark: t.mark,
      markSerial: t.markSerial,
      target: pane == null ? null : () => _targetOf(m.panes[1 - pane]),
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
      onPin: t.flat || t.fs.isDisk ? null : () => m.togglePin(t),
      onOpenDisk: (d, title) {
        if (m.tabs.length >= kMaxTabs) {
          pcToast(context, 'タブは$kMaxTabs個までです。どれか閉じてください');
          return;
        }
        m.openPath(d, title, '/', '/', parent: t.id);
      },
      onOpenDir: (e) {
        if (m.tabs.length >= kMaxTabs) {
          pcToast(context, 'タブは$kMaxTabs個までです。どれか閉じてください');
          return;
        }
        m.openPath(t.fs, e.name, e.path, Cfg.rootOf(e.path), parent: t.id);
      },
      onPath: (p) {
        t.path = p;
        m.touch();
      },
    );
  }

  /// 全部のタブを作ったまま、今出すものだけ場所を与える（切り替えても中身が残る）
  Widget _panes(BoxConstraints box) {
    final act = m.active.clamp(0, m.tabs.length - 1);
    final half = box.maxHeight / 2;
    final children = <Widget>[];
    for (var i = 0; i < m.tabs.length; i++) {
      final t = m.tabs[i];
      final pane = !m.split ? null : (t.id == m.panes[0] ? 0 : (t.id == m.panes[1] ? 1 : null));
      final shown = m.split ? pane != null : i == act;
      final focused = i == act;
      Widget child = _page(t, focused, pane: pane);
      child = Listener(
        onPointerDown: (_) {
          if (m.split && !focused) {
            m.active = i;
            m.touch();
          }
        },
        child: Container(
          foregroundDecoration: m.split
              ? BoxDecoration(border: Border.all(color: focused ? kPrompt : kRule, width: 1))
              : null,
          child: child,
        ),
      );
      children.add(Positioned(
        key: ValueKey<int>(t.id),
        left: 0,
        right: 0,
        top: pane == 1 ? half : 0.0,
        height: pane == null ? box.maxHeight : half,
        child: Offstage(offstage: !shown, child: TickerMode(enabled: shown, child: child)),
      ));
    }
    return Stack(children: children);
  }

  @override
  Widget build(BuildContext context) {
    if (m.tabs.isEmpty) return const Scaffold(backgroundColor: kBg);
    m.syncPanes();
    return Scaffold(
      key: _sk,
      backgroundColor: kBg,
      drawer: _drawer(),
      endDrawer: _drawer(),
      drawerEdgeDragWidth: 28,
      body: SafeArea(
        child: Column(
          children: [
            _strip(),
            Expanded(child: LayoutBuilder(builder: (c, box) => _panes(box))),
          ],
        ),
      ),
    );
  }
}
