import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

const defaultUrl = 'https://test-server.tail71fb16.ts.net/cmdbook/api/list';
const allTab = 'すべて';
const favTab = '★';
const noCat = '未整理';

void main() => runApp(MaterialApp(
      title: 'コマンド帳',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: const Color(0xFF2E7D5B), brightness: Brightness.dark),
      home: const Home(),
    ));

/// 同じコマンド（空白の違いは無視）は1つにまとめる
String keyOf(String cmd) => cmd.replaceAll(RegExp(r'\s+'), ' ').trim();

class Cmd {
  Cmd(this.cmd, this.desc, this.where, this.warn);
  final String cmd;
  final String desc;
  final String where; // srv: ssh で包める / in: サーバー内 / term: Termux側
  final bool warn;
  String get key => keyOf(cmd);
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  SharedPreferences? prefs;
  List<Cmd> cmds = [];
  // 自分で整理した内容。サーバーの更新では上書きしない
  Map<String, dynamic> items = {};
  List<String> cats = [];
  List<String> order = [];
  String tab = allTab;
  String query = '';
  String status = '';
  bool withResult = true;
  bool sorting = false;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    prefs = p;
    try {
      final s = jsonDecode(p.getString('state') ?? '{}') as Map<String, dynamic>;
      items = Map<String, dynamic>.from(s['items'] ?? {});
      cats = List<String>.from(s['cats'] ?? []);
      order = List<String>.from(s['order'] ?? []);
    } catch (_) {}
    withResult = p.getBool('withResult') ?? true;
    final cache = p.getString('cache');
    if (cache != null) {
      try {
        cmds = parse(cache);
      } catch (_) {}
    }
    setState(() {});
    await refresh();
  }

  List<Cmd> parse(String body) {
    final seen = <String, Cmd>{};
    for (final e in (jsonDecode(body)['commands'] as List)) {
      final c = Cmd('${e['cmd']}', '${e['desc'] ?? ''}', '${e['where'] ?? 'srv'}', e['warn'] == true);
      seen[c.key] = c; // 重複は後から書いた説明を使う
    }
    return seen.values.toList();
  }

  Future<void> refresh() async {
    setState(() => status = '読み込み中…');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client.getUrl(Uri.parse(prefs?.getString('url') ?? defaultUrl));
      final res = await req.close().timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) throw HttpException('HTTP ${res.statusCode}');
      final body = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 15));
      final list = parse(body);
      await prefs?.setString('cache', body);
      cmds = list;
      status = '';
    } catch (e) {
      status = 'サーバーに接続できません（Tailscaleを確認）。前回の一覧を表示中';
    } finally {
      client.close(force: true);
    }
    if (mounted) setState(() {});
  }

  void save() {
    prefs?.setString('state', jsonEncode({'items': items, 'cats': cats, 'order': order}));
    setState(() {});
  }

  Map<String, dynamic> meta(Cmd c) => Map<String, dynamic>.from(items[c.key] ?? {});
  void setMeta(Cmd c, String name, dynamic value) {
    items[c.key] = meta(c)..[name] = value;
    save();
  }

  String descOf(Cmd c) => meta(c)['desc'] ?? c.desc;
  String catOf(Cmd c) => meta(c)['cat'] ?? noCat;

  List<Cmd> sorted() {
    final pos = {for (var i = 0; i < order.length; i++) order[i]: i};
    final idx = {for (var i = 0; i < cmds.length; i++) cmds[i].key: i};
    return [...cmds]..sort((a, b) =>
        (pos[a.key] ?? order.length + idx[a.key]!).compareTo(pos[b.key] ?? order.length + idx[b.key]!));
  }

  List<Cmd> visible() {
    final q = query.toLowerCase();
    return sorted().where((c) {
      if (meta(c)['hidden'] == true) return false;
      if (tab == favTab && meta(c)['fav'] != true) return false;
      if (tab != allTab && tab != favTab && catOf(c) != tab) return false;
      return q.isEmpty || c.cmd.toLowerCase().contains(q) || descOf(c).toLowerCase().contains(q);
    }).toList();
  }

  void toast(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text), duration: const Duration(seconds: 2)));
  }

  /// {{名前}} や {{名前=初期値}} を入力してもらう
  Future<String?> fill(String cmd) async {
    final re = RegExp(r'\{\{([^{}=]+)(?:=([^{}]*))?\}\}');
    final inputs = <String, TextEditingController>{};
    for (final m in re.allMatches(cmd)) {
      inputs.putIfAbsent(m[1]!, () => TextEditingController(text: m[2] ?? ''));
    }
    if (inputs.isEmpty) return cmd;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('入力してからコピー'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            for (final e in inputs.entries)
              TextField(controller: e.value, autocorrect: false, decoration: InputDecoration(labelText: e.key)),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('やめる')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('コピー')),
        ],
      ),
    );
    if (ok != true) return null;
    return cmd.replaceAllMapped(re, (m) => inputs[m[1]]!.text);
  }

  Future<bool> confirm(String title, String body) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('やめる')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('OK')),
          ],
        ),
      ) ==
      true;

  Future<void> copy(Cmd c, {bool raw = false}) async {
    if (c.warn && !await confirm('注意が必要なコマンドです', '${descOf(c)}\n\n${c.cmd}')) return;
    final filled = await fill(c.cmd);
    if (filled == null) return;
    var out = filled;
    if (!raw && c.where == 'srv') {
      out = "ssh srv '${filled.replaceAll("'", "'\\''")}'";
      if (withResult) out += ' 2>&1 | termux-clipboard-set';
    }
    await Clipboard.setData(ClipboardData(text: out));
    if (!mounted) return;
    toast(!raw && c.where == 'in' ? 'コピーしました（サーバー内で貼る）' : 'コピーしました（Termuxで貼る）');
  }

  Future<String?> ask(String title, String initial) {
    final t = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(controller: t, autofocus: true, minLines: 1, maxLines: 4),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('やめる')),
          FilledButton(onPressed: () => Navigator.pop(ctx, t.text.trim()), child: const Text('OK')),
        ],
      ),
    );
  }

  Future<String?> newCat() async {
    final name = await ask('新しい分類の名前', '');
    if (name == null || name.isEmpty || [allTab, favTab, noCat].contains(name)) return null;
    if (!cats.contains(name)) cats.add(name);
    save();
    return name;
  }

  Future<void> menuFor(Cmd c) async {
    final fav = meta(c)['fav'] == true;
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final a in [
            ['raw', 'コマンドだけコピー（ssh を付けない）'],
            ['cat', '分類を移す（今: ${catOf(c)}）'],
            ['desc', '説明を書き直す'],
            ['fav', fav ? 'お気に入りから外す' : 'お気に入りに入れる'],
            ['del', '削除する'],
          ])
            ListTile(title: Text(a[1]), onTap: () => Navigator.pop(ctx, a[0])),
        ]),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'raw':
        await copy(c, raw: true);
      case 'fav':
        setMeta(c, 'fav', !fav);
      case 'del':
        setMeta(c, 'hidden', true);
        toast('削除しました（右上のメニューから戻せます）');
      case 'desc':
        final d = await ask('説明（空にすると元に戻る）', descOf(c));
        if (d != null) setMeta(c, 'desc', d.isEmpty ? null : d);
      case 'cat':
        var to = await showDialog<String>(
          context: context,
          builder: (ctx) => SimpleDialog(title: const Text('分類を移す'), children: [
            for (final n in [noCat, ...cats])
              SimpleDialogOption(onPressed: () => Navigator.pop(ctx, n), child: Text(n)),
            SimpleDialogOption(onPressed: () => Navigator.pop(ctx, ''), child: const Text('＋ 新しい分類')),
          ]),
        );
        if (to == '') to = await newCat();
        if (to != null) setMeta(c, 'cat', to);
    }
  }

  Future<void> editCat(String name) async {
    final to = await ask('分類の名前（空にすると分類を削除）', name);
    if (to == null || to == name || [allTab, favTab, noCat].contains(to)) return;
    final i = cats.indexOf(name);
    cats.removeAt(i);
    if (to.isNotEmpty && !cats.contains(to)) cats.insert(i, to);
    for (final e in items.values) {
      if (e['cat'] == name) e['cat'] = to.isEmpty ? null : to;
    }
    if (tab == name) tab = to.isEmpty ? allTab : to;
    save();
  }

  Future<void> showDeleted() async {
    final list = cmds.where((c) => meta(c)['hidden'] == true).toList();
    if (list.isEmpty) return toast('削除したものはありません');
    final c = await showDialog<Cmd>(
      context: context,
      builder: (ctx) => SimpleDialog(title: const Text('タップで元に戻す'), children: [
        for (final c in list)
          SimpleDialogOption(onPressed: () => Navigator.pop(ctx, c), child: Text('${descOf(c)}\n${c.cmd}')),
      ]),
    );
    if (c != null) setMeta(c, 'hidden', false);
  }

  void reorder(int from, int to) {
    final shown = visible().map((c) => c.key).toList();
    if (to > from) to--;
    shown.insert(to, shown.removeAt(from));
    final set = shown.toSet();
    var n = 0;
    order = [for (final c in sorted()) set.contains(c.key) ? shown[n++] : c.key];
    save();
  }

  Widget card(Cmd c) {
    final label = {'srv': 'サーバー', 'in': 'サーバー内', 'term': 'Termux'}[c.where] ?? c.where;
    return Card(
      key: ValueKey(c.key),
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: ListTile(
        onTap: sorting ? null : () => copy(c),
        onLongPress: sorting ? null : () => menuFor(c),
        title: Text('${meta(c)['fav'] == true ? '★ ' : ''}${descOf(c)}'),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text.rich(TextSpan(children: [
            TextSpan(
                text: '[$label]${c.warn ? ' ⚠' : ''} ',
                style: TextStyle(color: c.warn ? Colors.orangeAccent : Colors.white54)),
            TextSpan(text: c.cmd, style: const TextStyle(fontFamily: 'monospace', color: Color(0xFF8CE0B0))),
          ])),
        ),
        trailing: sorting ? const Icon(Icons.drag_handle) : const Icon(Icons.copy),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final list = visible();
    return Scaffold(
      appBar: AppBar(
        title: Text('コマンド帳（${list.length}）'),
        actions: [
          if (sorting) TextButton(onPressed: () => setState(() => sorting = false), child: const Text('完了')),
          IconButton(onPressed: refresh, icon: const Icon(Icons.refresh)),
          PopupMenuButton<String>(
            onSelected: (v) async {
              if (v == 'sort') setState(() => sorting = true);
              if (v == 'del') await showDeleted();
              if (v == 'url') {
                final u = await ask('一覧のURL（空で初期値）', prefs?.getString('url') ?? defaultUrl);
                if (u == null) return;
                u.isEmpty ? await prefs?.remove('url') : await prefs?.setString('url', u);
                await refresh();
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'sort', child: Text('並べ替え')),
              PopupMenuItem(value: 'del', child: Text('削除したもの')),
              PopupMenuItem(value: 'url', child: Text('サーバーの設定')),
            ],
          ),
        ],
      ),
      body: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: TextField(
              decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'コマンドや説明を検索'),
              onChanged: (v) => setState(() => query = v),
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(children: [
              for (final n in [allTab, favTab, noCat, ...cats])
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: GestureDetector(
                    onLongPress: cats.contains(n) ? () => editCat(n) : null,
                    child: ChoiceChip(label: Text(n), selected: tab == n, onSelected: (_) => setState(() => tab = n)),
                  ),
                ),
              ActionChip(label: const Text('＋'), onPressed: newCat),
            ]),
          ),
          SwitchListTile(
            dense: true,
            title: const Text('実行結果もクリップボードに入れる（サーバー用）'),
            value: withResult,
            onChanged: (v) {
              prefs?.setBool('withResult', v);
              setState(() => withResult = v);
            },
          ),
          if (status.isNotEmpty)
            Padding(padding: const EdgeInsets.all(8), child: Text(status, style: const TextStyle(color: Colors.orangeAccent))),
          Expanded(
            child: sorting
                ? ReorderableListView(onReorder: reorder, children: [for (final c in list) card(c)])
                : ListView.builder(itemCount: list.length, itemBuilder: (_, i) => card(list[i])),
          ),
        ]),
      ),
    );
  }
}
