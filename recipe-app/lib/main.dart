import 'dart:async';
import 'dart:convert';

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
      home: const HomePage(),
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

  Recipe({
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

// ---------------------------------------------------------------- 一覧

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  List<Recipe> _all = [];
  Set<String> _favs = {};
  String _q = '';
  bool _onlyFav = false;
  bool _loaded = false;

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
      _favs = (p.getStringList('favs') ?? <String>[]).toSet();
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

  bool _match(Recipe r) {
    if (_onlyFav && !_favs.contains(r.key)) return false;
    if (_q.isEmpty) return true;
    final q = _q.toLowerCase();
    return r.name.toLowerCase().contains(q) ||
        r.when.toLowerCase().contains(q) ||
        r.ingredients.any((e) => e.toLowerCase().contains(q));
  }

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    String? lastGroup;
    for (final r in _all.where(_match)) {
      if (r.group != lastGroup) {
        lastGroup = r.group;
        rows.add(Padding(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 4),
          child: Text(
            r.group,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.bold,
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
        ));
      }
      final fav = _favs.contains(r.key);
      rows.add(ListTile(
        title: Text(r.name),
        subtitle: r.when.isEmpty ? null : Text(r.when, maxLines: 2, overflow: TextOverflow.ellipsis),
        trailing: IconButton(
          icon: Icon(fav ? Icons.star : Icons.star_border, color: fav ? Colors.amber : null),
          onPressed: () => _toggleFav(r),
        ),
        onTap: () async {
          await Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => DetailPage(
              recipe: r,
              isFav: () => _favs.contains(r.key),
              onToggle: () => _toggleFav(r),
            ),
          ));
          if (mounted) setState(() {});
        },
      ));
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('レシピ'),
        actions: [
          IconButton(
            tooltip: '★だけ',
            icon: Icon(_onlyFav ? Icons.star : Icons.star_border),
            onPressed: () => setState(() => _onlyFav = !_onlyFav),
          ),
        ],
      ),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : Column(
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
                    onChanged: (v) => setState(() => _q = v.trim()),
                  ),
                ),
                Expanded(
                  child: rows.isEmpty
                      ? const Center(child: Text('見つかりません'))
                      : ListView(children: rows),
                ),
              ],
            ),
      bottomNavigationBar: const TimerBar(),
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
