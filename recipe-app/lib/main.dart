import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

final GlobalKey<NavigatorState> navKey = GlobalKey<NavigatorState>();
final TimerService timers = TimerService();

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const RecipeApp());
}

class RecipeApp extends StatelessWidget {
  const RecipeApp({super.key});

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFFE8833A);
    return MaterialApp(
      navigatorKey: navKey,
      title: 'レシピ',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: seed, useMaterial3: true),
      darkTheme: ThemeData(
        colorSchemeSeed: seed,
        brightness: Brightness.dark,
        useMaterial3: true,
      ),
      // 下のナビゲーションバーに画面が隠れないように、全画面に下の余白を入れる
      builder: (context, child) => ColoredBox(
        color: Theme.of(context).colorScheme.surface,
        child: SafeArea(top: false, child: child!),
      ),
      home: const Shell(),
    );
  }
}

// ---------------------------------------------------------------- データ

class Recipe {
  final String group;
  final String name;
  final String when;
  final String point;
  final List<String> ingredients;
  final List<String> steps;
  final bool old;

  Recipe({
    this.old = false,
    required this.group,
    required this.name,
    required this.when,
    required this.point,
    required this.ingredients,
    required this.steps,
  });

  String get key => '$group|$name';
}

Future<List<Recipe>> loadRecipes() async {
  final s = await rootBundle.loadString('assets/recipes.json');
  final j = jsonDecode(s) as Map<String, dynamic>;
  final out = <Recipe>[];
  for (final g in j['groups'] as List) {
    final gm = g as Map<String, dynamic>;
    for (final r in gm['recipes'] as List) {
      final rm = r as Map<String, dynamic>;
      out.add(Recipe(
        group: gm['group'] as String,
        old: (gm['old'] ?? false) as bool,
        name: rm['name'] as String,
        when: (rm['when'] ?? '') as String,
        point: (rm['point'] ?? '') as String,
        ingredients: List<String>.from(rm['ingredients'] as List),
        steps: List<String>.from(rm['steps'] as List),
      ));
    }
  }
  return out;
}

// ---------------------------------------------------------------- 分量の計算

String _fmtNum(double x, bool hadDecimal) {
  if (x >= 10) return x.round().toString();
  final whole = x.floor();
  final f = x - whole;
  if (f < 0.04) return '$whole';
  if (f > 0.96) return '${whole + 1}';
  if (!hadDecimal) {
    const table = <List<Object>>[
      [0.25, '1/4'],
      [1 / 3, '1/3'],
      [0.5, '1/2'],
      [2 / 3, '2/3'],
      [0.75, '3/4'],
    ];
    for (final t in table) {
      if ((f - (t[0] as double)).abs() < 0.04) {
        return whole == 0 ? (t[1] as String) : '$whole と${t[1]}';
      }
    }
  }
  var s = x.toStringAsFixed(1);
  if (s.endsWith('.0')) s = s.substring(0, s.length - 2);
  return s;
}

/// 材料の文字の中の数字を k 倍にする（W・倍・％・℃ の前の数字はそのまま）。
String scaleText(String s, double k) {
  if (k == 1.0) return s;
  final re = RegExp(r'(\d+(?:\.\d+)?)(?:/(\d+))?');
  final skip = RegExp(r'^\s?(W|w|倍|％|%|℃|度)');
  return s.replaceAllMapped(re, (m) {
    final rest = s.substring(m.end);
    if (skip.hasMatch(rest)) return m[0]!;
    var v = double.parse(m[1]!);
    if (m[2] != null) {
      final d = double.parse(m[2]!);
      if (d == 0) return m[0]!;
      v = v / d;
    }
    final hadDecimal = m[1]!.contains('.');
    return _fmtNum(v * k, hadDecimal);
  });
}

// ---------------------------------------------------------------- 手順の時間

/// 手順の文章から「30秒」「2〜3分」「1分30秒」のような時間を秒で取り出す。
/// 幅がある場合は短いほう（様子を見ながら足せるように）。
List<int> findTimes(String s) {
  final re = RegExp(r'(\d+)(?:\s*[〜~]\s*(\d+))?\s*(分|秒)(?!目)(?:(\d+)秒)?');
  final out = <int>[];
  for (final m in re.allMatches(s)) {
    final a = int.parse(m[1]!);
    final isMin = m[3] == '分';
    var sec = isMin ? a * 60 : a;
    if (m[2] == null && m[4] != null && isMin) {
      sec += int.parse(m[4]!);
    }
    if (sec > 0 && sec <= 3 * 3600 && !out.contains(sec)) out.add(sec);
  }
  return out;
}

String fmtDur(int sec) {
  final m = sec ~/ 60;
  final r = sec % 60;
  if (m == 0) return '$r秒';
  if (r == 0) return '$m分';
  return '$m分$r秒';
}

String fmtClock(int sec) {
  if (sec < 0) sec = 0;
  final m = sec ~/ 60;
  final r = sec % 60;
  return '${m.toString().padLeft(2, '0')}:${r.toString().padLeft(2, '0')}';
}

// ---------------------------------------------------------------- タイマー

class RunningTimer {
  final int id;
  final String label;
  final DateTime end;
  bool done = false;
  RunningTimer(this.id, this.label, this.end);

  int get remaining => end.difference(DateTime.now()).inSeconds + 1;
}

class TimerService extends ChangeNotifier {
  final List<RunningTimer> items = [];
  final AudioPlayer _player = AudioPlayer();
  Timer? _tick;
  Timer? _vib;
  int _seq = 0;
  bool _dialogOpen = false;

  void start(String label, int sec) {
    items.add(RunningTimer(_seq++, label, DateTime.now().add(Duration(seconds: sec))));
    _tick ??= Timer.periodic(const Duration(seconds: 1), (_) => _onTick());
    _syncWake();
    notifyListeners();
  }

  void cancel(int id) {
    items.removeWhere((t) => t.id == id);
    if (!items.any((t) => t.done)) _stopSound();
    _syncWake();
    notifyListeners();
  }

  void _onTick() {
    final now = DateTime.now();
    var fired = false;
    for (final t in items) {
      if (!t.done && !now.isBefore(t.end)) {
        t.done = true;
        fired = true;
      }
    }
    if (fired) _startAlarm();
    if (items.isEmpty) {
      _tick?.cancel();
      _tick = null;
    }
    notifyListeners();
  }

  void _startAlarm() {
    try {
      _player.setReleaseMode(ReleaseMode.loop);
      _player.play(AssetSource('beep.wav'));
    } catch (_) {}
    _vib ??= Timer.periodic(const Duration(milliseconds: 900), (_) {
      HapticFeedback.vibrate();
    });
    HapticFeedback.vibrate();
    _syncWake();
    _showDialog();
  }

  void _stopSound() {
    try {
      _player.stop();
    } catch (_) {}
    _vib?.cancel();
    _vib = null;
  }

  void _syncWake() {
    final on = items.isNotEmpty;
    try {
      WakelockPlus.toggle(enable: on);
    } catch (_) {}
  }

  void _showDialog() {
    if (_dialogOpen) return;
    final ctx = navKey.currentState?.overlay?.context;
    if (ctx == null) return;
    _dialogOpen = true;
    showDialog<void>(
      context: ctx,
      barrierDismissible: false,
      builder: (dctx) => AlertDialog(
        title: const Text('タイマー終了'),
        content: ListenableBuilder(
          listenable: this,
          builder: (_, __) {
            final names = items.where((t) => t.done).map((t) => '・${t.label}').toList();
            return Text(names.isEmpty ? '終了しました' : names.join('\n'));
          },
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(dctx).pop(),
            child: const Text('止める'),
          ),
        ],
      ),
    ).then((_) {
      _dialogOpen = false;
      items.removeWhere((t) => t.done);
      _stopSound();
      _syncWake();
      notifyListeners();
    });
  }
}

class TimerBar extends StatelessWidget {
  const TimerBar({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: timers,
      builder: (context, _) {
        if (timers.items.isEmpty) return const SizedBox.shrink();
        final cs = Theme.of(context).colorScheme;
        return Material(
          color: cs.secondaryContainer,
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final t in timers.items)
                  ListTile(
                    dense: true,
                    leading: Icon(t.done ? Icons.alarm_on : Icons.timer),
                    title: Text(t.label, maxLines: 1, overflow: TextOverflow.ellipsis),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          t.done ? '終了' : fmtClock(t.remaining),
                          style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close),
                          onPressed: () => timers.cancel(t.id),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

// ---------------------------------------------------------------- 献立のデータ

const String kDefaultBase = 'https://test-server.tail71fb16.ts.net';

class MenuDay {
  final String date;
  final String dow;
  final List<String> meals;
  final String prep;
  MenuDay(this.date, this.dow, this.meals, this.prep);

  String get label {
    final p = date.split('-');
    if (p.length != 3) return date;
    return '${int.parse(p[1])}/${int.parse(p[2])}（$dow）';
  }
}

class ShopGroup {
  final String group;
  final List<String> items;
  ShopGroup(this.group, this.items);
}

class MenuData {
  final List<String> labels;
  final List<MenuDay> days;
  final List<ShopGroup> shop;
  MenuData(this.labels, this.days, this.shop);
}

MenuData parseMenu(String body) {
  final j = jsonDecode(body) as Map<String, dynamic>;
  final labels = List<String>.from((j['labels'] ?? ['朝', '昼', '夜']) as List);
  final days = <MenuDay>[];
  for (final d in j['days'] as List) {
    final m = d as Map<String, dynamic>;
    days.add(MenuDay(
      m['date'] as String,
      m['dow'] as String,
      List<String>.from(m['meals'] as List),
      (m['prep'] ?? '') as String,
    ));
  }
  final shop = <ShopGroup>[];
  for (final g in (j['shop'] ?? []) as List) {
    final m = g as Map<String, dynamic>;
    shop.add(ShopGroup(m['group'] as String, List<String>.from(m['items'] as List)));
  }
  return MenuData(labels, days, shop);
}

String ymd(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

// 献立の文章から、関係するレシピを探す（文章の中にレシピ名の一部が6文字以上ある、または下の対応表）
const Map<String, List<String>> kAlias = {
  'スープジャーの雑炊': [
    '鶏むねミンチの豆乳雑炊（5種の味）',
    '肉味噌の豆乳坦々風雑炊（スープジャー400ml）',
    '雑炊の作り方・持っていき方',
    '雑炊の味付け5種',
    'めんつゆベースの雑炊（足し算）',
  ],
  '味玉': ['めんつゆの味玉'],
  '茹で置き': ['日曜の茹で置き（鍋1つ・約30分）'],
  '米2合': ['冷凍ご飯（約82g×8個）'],
  'キムチ和え': ['茹で豚のキムチうどん'],
  'フライパン蒸し': ['茹で豚と豆腐のゴマポン蒸し'],
  '鍋カレー': ['鍋カレー（ルウ）'],
};

// レンジ → コンロ加熱で名前を変えたレシピ（★を引き継ぐ。キーは「グループ|名前」）
const Map<String, String> kRenamed = {
  '朝|レンジのスクランブルエッグ': '朝|スクランブルエッグ',
  '朝|レンジの温泉卵風': '朝|蒸し焼きの半熟目玉焼き',
  '夜|レンジカレー（ルウ）': '夜|鍋カレー（ルウ）',
  '共通|レンジだけのチャーハン': '共通|フライパンチャーハン',
  '共通|鶏コマのレンジほぐしチキン': '共通|鶏コマのほぐしチキン',
};

int _lcs(String a, String b) {
  var best = 0;
  var prev = List<int>.filled(b.length + 1, 0);
  for (var i = 1; i <= a.length; i++) {
    final cur = List<int>.filled(b.length + 1, 0);
    for (var j = 1; j <= b.length; j++) {
      if (a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1)) {
        cur[j] = prev[j - 1] + 1;
        if (cur[j] > best) best = cur[j];
      }
    }
    prev = cur;
  }
  return best;
}

String _recipeKey(String name) => name
    .replaceAll(RegExp(r'[（(][^）)]*[）)]'), '')
    .replaceAll(RegExp(r'\s'), '')
    .replaceAll('の作り方・持っていき方', '');

List<Recipe> findRecipes(String text, List<Recipe> all) {
  final out = <Recipe>[];
  void add(Recipe r) {
    if (!out.contains(r)) out.add(r);
  }

  // 鶏むねこまの雑炊は、その日の味のレシピと下茹でだけを出す
  final koma = text.contains('スープジャーの雑炊') && text.contains('鶏むねこま');
  // 肉味噌の雑炊（12/21〜）は、その日の味のレシピだけを出す
  final niku = text.contains('スープジャーの雑炊') && text.contains('肉味噌50g');
  final nikuName = text.contains('インスタント味噌汁')
      ? '肉味噌雑炊（味噌汁味）'
      : text.contains('めんつゆ')
          ? '肉味噌雑炊（めんつゆ味）'
          : text.contains('焼肉のタレ')
              ? '肉味噌雑炊（ピリ辛焼肉味）'
              : '肉味噌雑炊（赤みそ味）';
  kAlias.forEach((k, list) {
    final names = niku && k == 'スープジャーの雑炊'
        ? [nikuName]
        : koma && k == 'スープジャーの雑炊'
        ? [
            text.contains('豆乳') ? '鶏むねこまの豆乳みそ雑炊' : '鶏むねこまの赤みそ雑炊',
            '鶏むねこまの下茹で（5食分）',
          ]
        : list;
    if (text.contains(k)) {
      for (final r in all) {
        if (names.contains(r.name)) add(r);
      }
    }
  });
  for (final r in all) {
    final key = _recipeKey(r.name);
    if (key.length < 5) continue;
    final need = key.length < 6 ? key.length : 6;
    if (_lcs(key, text) >= need) add(r);
  }
  return out.take(4).toList();
}

// ---------------------------------------------------------------- 全体（タブ）

class Shell extends StatefulWidget {
  const Shell({super.key});

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  List<Recipe> _all = [];
  Set<String> _favs = {};
  String _q = '';
  bool _onlyFav = false;
  bool _loaded = false;
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final list = await loadRecipes();
    final p = await SharedPreferences.getInstance();
    setState(() {
      _all = list;
      _favs = (p.getStringList('favs') ?? <String>[])
          .map((k) => kRenamed[k] ?? k)
          .toSet();
      _loaded = true;
    });
  }

  Future<void> _toggleFav(Recipe r) async {
    setState(() {
      if (!_favs.remove(r.key)) _favs.add(r.key);
    });
    final p = await SharedPreferences.getInstance();
    await p.setStringList('favs', _favs.toList());
  }

  Future<void> _open(Recipe r) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => DetailPage(
        recipe: r,
        isFav: () => _favs.contains(r.key),
        onToggle: () => _toggleFav(r),
      ),
    ));
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_tab == 0 ? '献立' : 'レシピ'),
        actions: [
          if (_tab == 1)
            IconButton(
              tooltip: '★だけ',
              icon: Icon(_onlyFav ? Icons.star : Icons.star_border),
              onPressed: () => setState(() => _onlyFav = !_onlyFav),
            ),
        ],
      ),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : IndexedStack(
              index: _tab,
              children: [
                MenuTab(recipes: _all, onOpen: _open),
                RecipesTab(
                  recipes: _all,
                  favs: _favs,
                  query: _q,
                  onlyFav: _onlyFav,
                  onQuery: (v) => setState(() => _q = v.trim()),
                  onToggleFav: _toggleFav,
                  onOpen: _open,
                ),
              ],
            ),
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const TimerBar(),
          NavigationBar(
            selectedIndex: _tab,
            onDestinationSelected: (i) => setState(() => _tab = i),
            destinations: const [
              NavigationDestination(icon: Icon(Icons.calendar_month), label: '献立'),
              NavigationDestination(icon: Icon(Icons.menu_book), label: 'レシピ'),
            ],
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- レシピ一覧

class RecipesTab extends StatelessWidget {
  final List<Recipe> recipes;
  final Set<String> favs;
  final String query;
  final bool onlyFav;
  final ValueChanged<String> onQuery;
  final void Function(Recipe) onToggleFav;
  final void Function(Recipe) onOpen;

  const RecipesTab({
    super.key,
    required this.recipes,
    required this.favs,
    required this.query,
    required this.onlyFav,
    required this.onQuery,
    required this.onToggleFav,
    required this.onOpen,
  });

  bool _match(Recipe r) {
    if (onlyFav && !favs.contains(r.key)) return false;
    if (query.isEmpty) return true;
    final q = query.toLowerCase();
    return r.name.toLowerCase().contains(q) ||
        r.when.toLowerCase().contains(q) ||
        r.ingredients.any((e) => e.toLowerCase().contains(q));
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    Widget header(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 4),
          child: Text(
            text,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.bold,
              color: primary,
            ),
          ),
        );
    Widget tile(Recipe r) {
      final fav = favs.contains(r.key);
      return ListTile(
        title: Text(r.name),
        subtitle: r.when.isEmpty ? null : Text(r.when, maxLines: 2, overflow: TextOverflow.ellipsis),
        trailing: IconButton(
          icon: Icon(fav ? Icons.star : Icons.star_border, color: fav ? Colors.amber : null),
          onPressed: () => onToggleFav(r),
        ),
        onTap: () => onOpen(r),
      );
    }

    // グループ見出し付きで並べる
    List<Widget> grouped(Iterable<Recipe> list) {
      final out = <Widget>[];
      String? lastGroup;
      for (final r in list) {
        if (r.group != lastGroup) {
          lastGroup = r.group;
          out.add(header(r.group));
        }
        out.add(tile(r));
      }
      return out;
    }

    final matched = recipes.where(_match).toList();
    final rows = <Widget>[];
    if (query.isNotEmpty || onlyFav) {
      // 検索中・★だけ表示中は、過去のレシピも含めてそのまま並べる
      rows.addAll(grouped(matched));
    } else {
      final starred = matched.where((r) => favs.contains(r.key)).toList();
      final current = matched.where((r) => !r.old && !favs.contains(r.key));
      final past = matched.where((r) => r.old && !favs.contains(r.key)).toList();
      if (starred.isNotEmpty) {
        rows.add(header('★ お気に入り'));
        rows.addAll(starred.map(tile));
      }
      rows.addAll(grouped(current));
      if (past.isNotEmpty) {
        rows.add(ExpansionTile(
          title: Text('過去のレシピ（${past.length}品）', style: TextStyle(fontWeight: FontWeight.bold, color: primary)),
          children: grouped(past),
        ));
      }
    }
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: TextField(
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              hintText: '料理名・材料・曜日で探す',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            onChanged: onQuery,
          ),
        ),
        Expanded(
          child: rows.isEmpty
              ? const Center(child: Text('見つかりません'))
              : ListView(children: rows),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- 献立

class MenuTab extends StatefulWidget {
  final List<Recipe> recipes;
  final void Function(Recipe) onOpen;

  const MenuTab({super.key, required this.recipes, required this.onOpen});

  @override
  State<MenuTab> createState() => _MenuTabState();
}

class _MenuTabState extends State<MenuTab> with AutomaticKeepAliveClientMixin {
  MenuData? _data;
  String _base = kDefaultBase;
  String _err = '';
  bool _loading = false;
  bool _offline = false;
  String _savedAt = '';
  final Map<String, List<Recipe>> _found = {};

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _boot();
  }

  Future<void> _boot() async {
    final p = await SharedPreferences.getInstance();
    _base = p.getString('base') ?? kDefaultBase;
    final cached = p.getString('menu_cache');
    if (cached != null) {
      try {
        final d = parseMenu(cached);
        if (mounted) {
          setState(() {
            _data = d;
            _offline = true;
            _savedAt = p.getString('menu_cache_at') ?? '';
          });
        }
      } catch (_) {}
    }
    await _load();
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
      final req = await client.getUrl(Uri.parse('$_base/api/menu'));
      final res = await req.close().timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) {
        throw HttpException('HTTP ${res.statusCode}');
      }
      final body = await res.transform(utf8.decoder).join();
      client.close();
      final d = parseMenu(body);
      final p = await SharedPreferences.getInstance();
      final now = DateTime.now();
      final at = '${now.month}/${now.day} ${now.hour}:${now.minute.toString().padLeft(2, '0')}';
      await p.setString('menu_cache', body);
      await p.setString('menu_cache_at', at);
      if (mounted) {
        setState(() {
          _data = d;
          _offline = false;
          _err = '';
          _savedAt = at;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _err = 'サーバーにつながりません';
          _offline = _data != null;
        });
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _editBase() async {
    final c = TextEditingController(text: _base);
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('サーバーのアドレス'),
        content: TextField(
          controller: c,
          decoration: InputDecoration(hintText: kDefaultBase),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('やめる')),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(c.text.trim()), child: const Text('保存')),
        ],
      ),
    );
    c.dispose();
    if (v == null) return;
    var b = v.isEmpty ? kDefaultBase : v;
    if (!b.contains('://')) b = 'https://$b';
    while (b.endsWith('/')) {
      b = b.substring(0, b.length - 1);
    }
    final p = await SharedPreferences.getInstance();
    await p.setString('base', b);
    setState(() => _base = b);
    await _load();
  }

  List<Recipe> _recipesFor(String text) =>
      _found.putIfAbsent(text, () => findRecipes(text, widget.recipes));

  Widget _mealRow(String label, String text,
      {List<Recipe> extra = const [], String dow = ''}) {
    final cs = Theme.of(context).colorScheme;
    final rs = <Recipe>[..._recipesFor(text)];
    for (final r in extra) {
      if (!rs.contains(r)) rs.add(r);
    }
    // 「火の夜」のように曜日つきで書かれたレシピも拾う。それでも無ければ同じ時間帯のレシピを候補にする
    if (dow.isNotEmpty && (label == '朝' || label == '昼' || label == '夜')) {
      for (final r in widget.recipes) {
        if (r.when.contains('$dowの$label') && !rs.contains(r)) rs.add(r);
      }
      if (rs.isEmpty) {
        for (final r in widget.recipes) {
          if (!r.old && r.group == label) rs.add(r);
        }
      }
    }
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: rs.isEmpty ? null : () => _pick(label, rs),
      child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 46,
            padding: const EdgeInsets.symmetric(vertical: 3),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: cs.primaryContainer,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              label,
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: cs.onPrimaryContainer),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(text, style: const TextStyle(fontSize: 15, height: 1.4)),
                if (rs.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Wrap(
                      spacing: 6,
                      children: [
                        for (final r in rs.take(6))
                          ActionChip(
                            visualDensity: VisualDensity.compact,
                            avatar: const Icon(Icons.menu_book_outlined, size: 16),
                            label: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 200),
                              child: Text(r.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                            ),
                            onPressed: () => widget.onOpen(r),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    ));
  }

  Future<void> _pick(String label, List<Recipe> rs) async {
    if (rs.length == 1) {
      widget.onOpen(rs.first);
      return;
    }
    final r = await showModalBottomSheet<Recipe>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text('$labelのレシピ', style: const TextStyle(fontWeight: FontWeight.bold)),
            ),
            for (final x in rs)
              ListTile(
                leading: const Icon(Icons.menu_book_outlined),
                title: Text(x.name),
                onTap: () => Navigator.of(ctx).pop(x),
              ),
          ],
        ),
      ),
    );
    if (r != null) widget.onOpen(r);
  }

  Recipe? _byName(String n) {
    for (final r in widget.recipes) {
      if (r.name == n) return r;
    }
    return null;
  }

  // 仕込みの行に出すレシピ（日曜は味セット、平日は夜の仕込み、翌日の昼が雑炊ならその味とたれ）
  List<Recipe> _prepRecipes(MenuDay d, MenuDay? next) {
    final out = <Recipe>[];
    void add(Recipe? r) {
      if (r != null && !out.contains(r)) out.add(r);
    }

    add(_byName(d.dow == '日' ? '日曜の味仕込み（雑炊の味セット5個）' : '平日の夜の仕込み（月〜金）'));
    if (next != null && next.meals.length > 1) {
      final lunch = next.meals[1];
      for (final r in findRecipes(lunch, widget.recipes)) {
        add(r);
      }
      if (lunch.contains('雑炊')) add(_byName('雑炊の作り置きだれ5種'));
    }
    return out;
  }

  Widget _dayBody(MenuDay d, MenuData data, MenuDay? next) {
    final rows = <Widget>[];
    for (var i = 0; i < d.meals.length; i++) {
      final label = i < data.labels.length ? data.labels[i] : '';
      rows.add(_mealRow(label, d.meals[i], dow: d.dow));
    }
    final preps = d.prep
        .split(RegExp(r'[\n]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    final extra = _prepRecipes(d, next);
    final nextLunch = (next != null && next.meals.length > 1) ? next.meals[1] : '';
    if (preps.isEmpty && nextLunch.contains('雑炊')) {
      preps.add('明日の昼の雑炊の味付けを仕込む');
    }
    for (var i = 0; i < preps.length; i++) {
      rows.add(_mealRow(
        i == 0 ? '仕込み' : '',
        i == 0 ? '（明日の分）${preps[i]}' : preps[i],
        extra: i == 0 ? extra : const [],
      ));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: rows);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final cs = Theme.of(context).colorScheme;
    final data = _data;
    if (data == null || data.days.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_loading) const CircularProgressIndicator() else Text(_err.isEmpty ? '' : _err),
              const SizedBox(height: 12),
              if (!_loading) FilledButton(onPressed: _load, child: const Text('もう一度読み込む')),
              TextButton(onPressed: _editBase, child: const Text('サーバーのアドレスを変更')),
            ],
          ),
        ),
      );
    }

    final todayStr = ymd(DateTime.now());
    var ti = data.days.indexWhere((x) => x.date == todayStr);
    final stale = ti < 0;
    if (stale) ti = 0;
    final today = data.days[ti];
    final others = <MenuDay>[
      for (var i = 0; i < data.days.length; i++)
        if (i != ti) data.days[i],
    ];

    final status = _offline
        ? 'オフライン表示（$_savedAt に保存した分）'
        : (_savedAt.isEmpty ? '' : '$_savedAt に更新');

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
        children: [
          if (status.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                status,
                style: TextStyle(fontSize: 12, color: _offline ? cs.error : cs.onSurfaceVariant),
              ),
            ),
          Card(
            elevation: 0,
            color: cs.surfaceContainerHighest,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    stale ? '${today.label}の献立（古いデータ）' : '今日の献立  ${today.label}',
                    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 4),
                  _dayBody(today, data, ti + 1 < data.days.length ? data.days[ti + 1] : null),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          const Padding(
            padding: EdgeInsets.only(left: 4, bottom: 4),
            child: Text('これからの献立', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
          ),
          for (final d in others)
            ExpansionTile(
              tilePadding: const EdgeInsets.symmetric(horizontal: 4),
              title: Text(d.label),
              childrenPadding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              children: [_dayBody(d, data, data.days.indexOf(d) + 1 < data.days.length ? data.days[data.days.indexOf(d) + 1] : null)],
            ),
          const Divider(),
          if (data.shop.isNotEmpty)
            ExpansionTile(
              tilePadding: const EdgeInsets.symmetric(horizontal: 4),
              leading: const Icon(Icons.shopping_cart_outlined),
              title: const Text('買うものリスト'),
              childrenPadding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final g in data.shop) ...[
                  Padding(
                    padding: const EdgeInsets.only(top: 10, bottom: 2),
                    child: Text(
                      g.group,
                      style: TextStyle(fontWeight: FontWeight.bold, color: cs.primary),
                    ),
                  ),
                  for (final it in g.items)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Text('・$it', style: const TextStyle(fontSize: 15, height: 1.35)),
                    ),
                ],
              ],
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(onPressed: _editBase, child: const Text('サーバーのアドレスを変更')),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- 詳細

class DetailPage extends StatefulWidget {
  final Recipe recipe;
  final bool Function() isFav;
  final VoidCallback onToggle;

  const DetailPage({
    super.key,
    required this.recipe,
    required this.isFav,
    required this.onToggle,
  });

  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  static const scales = <double>[0.5, 1, 1.5, 2, 3, 4];
  int _si = 1;

  String get _scaleLabel {
    final k = scales[_si];
    return k == k.roundToDouble() ? '×${k.toInt()}' : '×$k';
  }

  String _buildMessage(String q) {
    final r = widget.recipe;
    final k = scales[_si];
    final b = StringBuffer();
    b.writeln('【レシピ相談】レシピアプリ（recipe-app）のレシピについてです。');
    b.writeln('レシピ：${r.name}（${r.group}）');
    if (r.when.isNotEmpty) b.writeln('使う場面：${r.when}');
    b.writeln('分量：$_scaleLabel');
    b.writeln('材料：');
    for (final m in r.ingredients) {
      b.writeln('・${scaleText(m, k)}');
    }
    b.writeln('作り方：');
    for (var i = 0; i < r.steps.length; i++) {
      b.writeln('${i + 1}. ${r.steps[i]}');
    }
    if (r.point.isNotEmpty) b.writeln('ポイント：${r.point}');
    b.writeln();
    b.writeln('聞きたいこと・直したいこと：');
    b.writeln(q.trim().isEmpty ? '（ここに書く）' : q.trim());
    return b.toString();
  }

  Future<void> _ask() async {
    final c = TextEditingController();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(ctx).viewInsets.bottom + 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Claudeに相談：${widget.recipe.name}',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 4),
            const Text(
              'レシピの内容つきで送ります。質問も、直したいところも書けます。',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: c,
              autofocus: true,
              minLines: 3,
              maxLines: 6,
              decoration: const InputDecoration(
                hintText: '例：味が薄かった。甜麺醤で作り直したい',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.copy),
                    label: const Text('コピー'),
                    onPressed: () async {
                      final t = _buildMessage(c.text);
                      Navigator.of(ctx).pop();
                      await Clipboard.setData(ClipboardData(text: t));
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('コピーしました'),
                            duration: Duration(seconds: 1),
                          ),
                        );
                      }
                    },
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton.icon(
                    icon: const Icon(Icons.send),
                    label: const Text('共有で送る'),
                    onPressed: () async {
                      final t = _buildMessage(c.text);
                      Navigator.of(ctx).pop();
                      await Share.share(t);
                    },
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    c.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.recipe;
    final k = scales[_si];
    final cs = Theme.of(context).colorScheme;
    final fav = widget.isFav();

    return Scaffold(
      appBar: AppBar(
        title: Text(r.name, style: const TextStyle(fontSize: 17)),
        actions: [
          IconButton(
            tooltip: 'Claudeに相談',
            icon: const Icon(Icons.chat_outlined),
            onPressed: _ask,
          ),
          IconButton(
            icon: Icon(fav ? Icons.star : Icons.star_border, color: fav ? Colors.amber : null),
            onPressed: () {
              widget.onToggle();
              setState(() {});
            },
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          if (r.when.isNotEmpty)
            Text(r.when, style: TextStyle(color: cs.onSurfaceVariant)),
          const SizedBox(height: 12),
          Row(
            children: [
              const Text('材料', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              const Spacer(),
              IconButton.filledTonal(
                icon: const Icon(Icons.remove),
                onPressed: _si > 0 ? () => setState(() => _si--) : null,
              ),
              SizedBox(
                width: 64,
                child: Text(
                  _scaleLabel,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                ),
              ),
              IconButton.filledTonal(
                icon: const Icon(Icons.add),
                onPressed: _si < scales.length - 1 ? () => setState(() => _si++) : null,
              ),
            ],
          ),
          if (k != 1.0)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                '分量は目安です。味は見ながら足してください',
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
              ),
            ),
          for (final m in r.ingredients)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('・', style: TextStyle(fontSize: 16)),
                  Expanded(child: Text(scaleText(m, k), style: const TextStyle(fontSize: 16))),
                ],
              ),
            ),
          const SizedBox(height: 20),
          const Text('作り方', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          for (var i = 0; i < r.steps.length; i++) _stepTile(i, r, cs),
          if (r.point.isNotEmpty) ...[
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: cs.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text('ポイント：${r.point}'),
            ),
          ],
        ],
      ),
      bottomNavigationBar: const TimerBar(),
    );
  }

  Widget _stepTile(int i, Recipe r, ColorScheme cs) {
    final text = r.steps[i];
    final times = findTimes(text);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 12,
            backgroundColor: cs.primaryContainer,
            child: Text('${i + 1}', style: TextStyle(fontSize: 13, color: cs.onPrimaryContainer)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(text, style: const TextStyle(fontSize: 16, height: 1.4)),
                if (times.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Wrap(
                      spacing: 8,
                      children: [
                        for (final sec in times)
                          ActionChip(
                            avatar: const Icon(Icons.timer_outlined, size: 18),
                            label: Text(fmtDur(sec)),
                            onPressed: () {
                              timers.start('${r.name} 手順${i + 1}', sec);
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text('${fmtDur(sec)}のタイマーを開始'),
                                  duration: const Duration(seconds: 1),
                                ),
                              );
                            },
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
