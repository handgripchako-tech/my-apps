import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

// APKは自宅サーバーの置き場（/apk/）から取る。Tailscale が繋がっていれば外でも使える。
const defaultServer = 'http://100.102.7.80:5000';
const channel = MethodChannel('chako/store');

// ---- PC-98 風の配色（music-app と同じ） ----
const String kMono = 'DotGothic16';
const Color kBg = Color(0xFF000000);
const Color kLine = Color(0xFFC8C8C8);
const Color kYellow = Color(0xFFFFE600);
const Color kCyan = Color(0xFF00E5E5);
const Color kGreen = Color(0xFF39FF39);
const Color kRed = Color(0xFFFF4040);
const Color kBtn = Color(0xFFB4B4B4);
const Color kTxt = Color(0xFFF2F2F2);
const Color kMut = Color(0xFF9A9A9A);

void main() => runApp(const StoreApp());

class StoreApp extends StatelessWidget {
  const StoreApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'ストア',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        useMaterial3: false,
        fontFamily: kMono,
        scaffoldBackgroundColor: kBg,
        canvasColor: kBg,
        colorScheme: const ColorScheme.dark(primary: kCyan, secondary: kYellow, surface: kBg),
        splashFactory: NoSplash.splashFactory,
        dialogTheme: const DialogThemeData(
          backgroundColor: kBg,
          shape: RoundedRectangleBorder(side: BorderSide(color: kLine, width: 2)),
        ),
        snackBarTheme: const SnackBarThemeData(
          backgroundColor: Color(0xFF262626),
          contentTextStyle: TextStyle(fontFamily: kMono, color: kTxt),
          shape: RoundedRectangleBorder(),
        ),
        bottomSheetTheme: const BottomSheetThemeData(
          backgroundColor: kBg,
          shape: RoundedRectangleBorder(side: BorderSide(color: kLine, width: 2)),
        ),
      ),
      home: const StorePage(),
    );
  }
}

/// PC-98 風の立体ボタン（白い上左・暗い下右の縁）
class PcBtn extends StatelessWidget {
  const PcBtn(this.label, {super.key, this.onTap, this.bg = kBtn, this.fg = Colors.black, this.width});
  final String label;
  final VoidCallback? onTap;
  final Color bg;
  final Color fg;
  final double? width;
  @override
  Widget build(BuildContext context) {
    return Material(
      color: onTap == null ? const Color(0xFF555555) : bg,
      child: InkWell(
        onTap: onTap,
        child: Container(
          width: width,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          alignment: Alignment.center,
          decoration: const BoxDecoration(
            border: Border(
              top: BorderSide(color: Colors.white70, width: 2),
              left: BorderSide(color: Colors.white70, width: 2),
              bottom: BorderSide(color: Color(0xFF555555), width: 2),
              right: BorderSide(color: Color(0xFF555555), width: 2),
            ),
          ),
          child: Text(label,
              maxLines: 1,
              style: TextStyle(color: fg, fontSize: 14, fontWeight: FontWeight.bold, fontFamily: kMono)),
        ),
      ),
    );
  }
}

/// ブロックで進み具合を見せるバー
class BlockBar extends StatelessWidget {
  const BlockBar(this.value, {super.key, this.color = kGreen});
  final double value;
  final Color color;
  @override
  Widget build(BuildContext context) {
    const n = 12;
    final on = (value.clamp(0.0, 1.0) * n).round();
    return Row(
      children: List.generate(
        n,
        (i) => Expanded(
          child: Container(
            height: 10,
            margin: const EdgeInsets.only(right: 2),
            color: i < on ? color : const Color(0xFF2A2A2A),
          ),
        ),
      ),
    );
  }
}

class AppDef {
  final String tag;
  final String name;
  final String package;
  final String desc;
  AppDef(this.tag, this.name, this.package, this.desc);
  factory AppDef.fromJson(Map<String, dynamic> j) => AppDef(
        '${j['tag']}',
        '${j['name'] ?? j['tag']}',
        '${j['package'] ?? ''}',
        '${j['desc'] ?? ''}',
      );
}

class Entry {
  final AppDef def;
  final String assetId; // サーバー上のファイル名（版ごとに変わる）
  final String assetName;
  final String url; // サーバー上の場所（/apk/dl/...）
  final int size;
  final DateTime time;
  Map? installed; // versionName / versionCode / updated(ms)
  String? recordedAsset; // ストアが入れた時の assetId
  String notes = ''; // リリースの更新内容
  Entry(this.def, this.assetId, this.assetName, this.url, this.size, this.time);

  bool get isInstalled => installed != null;

  String? get build {
    final m = RegExp(r'-v(\d+)\.apk$').firstMatch(assetName);
    return m?.group(1);
  }

  bool get hasUpdate {
    if (!isInstalled) return false;
    if (recordedAsset != null) return recordedAsset != assetId;
    final up = installed!['updated'];
    if (up is int) {
      return time.isAfter(DateTime.fromMillisecondsSinceEpoch(up)
          .add(const Duration(minutes: 2)));
    }
    return false;
  }
}

class StorePage extends StatefulWidget {
  const StorePage({super.key});
  @override
  State<StorePage> createState() => _StorePageState();
}

class _StorePageState extends State<StorePage> with WidgetsBindingObserver {
  String server = defaultServer;
  bool loading = false;
  String? error;
  List<Entry> entries = [];
  final Map<String, double> progress = {}; // tag -> 0..1
  final Map<String, File> waitInstall = {}; // 裏で取り終わり、戻ったら入れるもの
  DateTime _lastNotify = DateTime.fromMillisecondsSinceEpoch(0);
  SharedPreferences? prefs;
  String? focusTag; // ntfy の通知から開いたアプリ（一番上に目立たせて出す）
  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // ストアを開いている最中に通知を押したとき
    channel.setMethodCallHandler((call) async {
      if (call.method == 'link' && call.arguments is String) _openLink(call.arguments as String);
      return null;
    });
    _init();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    if (waitInstall.isNotEmpty) {
      channel.invokeMethod('dl_clear').catchError((_) {});
      _installWaiting();
    }
    if (progress.isEmpty) load();
  }

  Future<void> _init() async {
    prefs = await SharedPreferences.getInstance();
    server = prefs!.getString('server') ?? defaultServer;
    _cleanApks();
    try {
      final t = await channel.invokeMethod('initial_link');
      if (t is String && t.isNotEmpty) focusTag = t;
    } catch (_) {}
    await load();
  }

  void _openLink(String tag) {
    setState(() => focusTag = tag);
    if (_scroll.hasClients) _scroll.jumpTo(0);
    if (progress.isEmpty) load();
  }

  void _cleanApks() {
    try {
      for (final f in Directory.systemTemp.listSync()) {
        if (f is File && f.path.endsWith('.apk')) f.deleteSync();
      }
    } catch (_) {}
  }

  Uri _u(String path) => Uri.parse(server.replaceAll(RegExp(r'/+$'), '') + path);

  List<AppDef> _defsFrom(List list) =>
      list.map((e) => AppDef.fromJson(Map<String, dynamic>.from(e))).toList();

  Future<void> load() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      Map<String, dynamic> j;
      try {
        final r = await http.get(_u('/apk/api/list')).timeout(const Duration(seconds: 15));
        if (r.statusCode != 200) throw 'サーバーのエラー (${r.statusCode})';
        j = Map<String, dynamic>.from(jsonDecode(utf8.decode(r.bodyBytes)));
      } on TimeoutException {
        throw 'サーバーにつながりません。Tailscale がオンか確認してください';
      } on SocketException {
        throw 'サーバーにつながりません。Tailscale がオンか確認してください';
      }
      var defs = _defsFrom((j['apps'] as List?) ?? []);
      if (defs.isNotEmpty) {
        await prefs?.setString('apps_json', jsonEncode(j['apps']));
      } else {
        final cached = prefs?.getString('apps_json');
        if (cached != null) defs = _defsFrom(jsonDecode(cached) as List);
      }
      final list = <Entry>[];
      for (final it in (j['items'] as List?) ?? []) {
        final m = Map<String, dynamic>.from(it);
        final tag = '${m['tag']}';
        final def = defs.firstWhere(
          (d) => d.tag == tag,
          orElse: () => AppDef(tag, tag.replaceAll('-latest', ''), '', ''),
        );
        final t = DateTime.tryParse('${m['time']}') ?? DateTime.now();
        final en = Entry(def, '${m['file']}', '${m['file']}', '${m['url']}', (m['size'] ?? 0) as int, t);
        en.notes = ('${m['notes'] ?? ''}').trim();
        list.add(en);
      }
      for (final e in list) {
        e.installed = null;
        if (e.def.package.isNotEmpty) {
          try {
            e.installed = await channel.invokeMethod('info', {'package': e.def.package});
          } catch (_) {}
        }
        _settlePending(e);
        e.recordedAsset = prefs?.getString('recf_${e.def.tag}');
      }
      // 並び: 更新あり → インストール済み → 未インストール、同順位は定義順
      int order(Entry e) => e.hasUpdate ? 0 : (e.isInstalled ? 1 : 2);
      int idx(Entry e) {
        final i = defs.indexWhere((d) => d.tag == e.def.tag);
        return i < 0 ? 999 : i;
      }

      list.sort((a, b) {
        final c = order(a).compareTo(order(b));
        return c != 0 ? c : idx(a).compareTo(idx(b));
      });
      setState(() => entries = list);
    } catch (e) {
      setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  // インストール要求のあと、実際に入れ替わったら「入れた版」として記録する
  void _settlePending(Entry e) {
    final p = prefs?.getString('pending_${e.def.tag}');
    if (p == null) return;
    final parts = p.split('|');
    if (parts.length != 2 || !parts[0].endsWith('.apk')) { // 昔（GitHub時代）の記録は捨てる
      prefs?.remove('pending_${e.def.tag}');
      return;
    }
    final ts = int.tryParse(parts[1]) ?? 0;
    final up = e.installed?['updated'];
    if (up is int && up >= ts) {
      prefs?.setString('recf_${e.def.tag}', parts[0]);
      prefs?.remove('pending_${e.def.tag}');
    } else if (DateTime.now().millisecondsSinceEpoch - ts > 3600 * 1000) {
      prefs?.remove('pending_${e.def.tag}');
    }
  }

  /// APKを取る。大きいファイルは途中で切れやすいので、切れたら続きから取り直す（Range）。
  /// 30秒データが来なければ切れたとみなして、つなぎ直す
  Future<File> _download(Entry e) async {
    final file = File('${Directory.systemTemp.path}/${e.assetName}');
    final total = e.size;
    var got = file.existsSync() ? file.lengthSync() : 0;
    if (total <= 0 || got > total) got = 0;
    String last = '';
    var lastShown = -1;
    for (var attempt = 0; attempt < 40; attempt++) {
      if (total > 0 && got == total) break;
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
      try {
        final req = await client.getUrl(_u(e.url));
        req.headers.set('User-Agent', 'chako-store');
        if (got > 0) req.headers.set('Range', 'bytes=$got-');
        final res = await req.close();
        if (res.statusCode == 200) {
          got = 0; // 続きに対応していないときは最初から
        } else if (res.statusCode != 206) {
          await res.drain();
          throw 'ダウンロード失敗 (${res.statusCode})';
        }
        final t = total > 0 ? total : res.contentLength;
        final sink = file.openWrite(mode: got > 0 ? FileMode.append : FileMode.write);
        try {
          await for (final chunk in res.timeout(const Duration(seconds: 30))) {
            sink.add(chunk);
            got += chunk.length;
            final per = t > 0 ? (got * 1000 ~/ t) : 0;
            if (per != lastShown && mounted) {
              lastShown = per;
              setState(() => progress[e.def.tag] = t > 0 ? got / t : 0);
              _notifyProgress();
            }
          }
        } finally {
          await sink.close();
        }
        if (total <= 0) return file; // 大きさが分からないときは、最後まで来たら終わり
      } catch (err) {
        last = '$err';
        if ('$err'.startsWith('ダウンロード失敗')) rethrow;
        await Future.delayed(const Duration(seconds: 2));
      } finally {
        client.close(force: true);
      }
    }
    if (total > 0 && file.lengthSync() != total) {
      throw 'ダウンロードが途中で止まりました。もう一度押すと続きから取ります（$last）';
    }
    return file;
  }

  String _nameOf(String tag) =>
      entries.firstWhere((x) => x.def.tag == tag, orElse: () => Entry(AppDef(tag, tag, '', ''), '', '', '', 0, DateTime.now())).def.name;

  /// 通知に今の進み具合を出す（0.7秒に1回まで）
  void _notifyProgress({bool force = false}) {
    if (progress.isEmpty) return;
    final now = DateTime.now();
    if (!force && now.difference(_lastNotify).inMilliseconds < 700) return;
    _lastNotify = now;
    final vals = progress.values.toList();
    final per = (vals.reduce((a, b) => a + b) / vals.length * 100).round().clamp(0, 100);
    final title = progress.length == 1
        ? '${_nameOf(progress.keys.first)}をダウンロード中'
        : '${progress.length}件をダウンロード中';
    channel.invokeMethod('dl_update', {'title': title, 'text': '$per%', 'percent': per}).catchError((_) {});
  }

  bool get _isFront =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  Future<void> _installFile(Entry e, File f) async {
    await prefs?.setString(
        'pending_${e.def.tag}', '${e.assetId}|${DateTime.now().millisecondsSinceEpoch}');
    final r = await channel.invokeMethod('install', {'path': f.path});
    if (r == 'need_permission' && mounted) {
      _toast('「この提供元のアプリを許可」をオンにして、もう一度押してください');
    }
  }

  Future<void> _installWaiting() async {
    final tags = waitInstall.keys.toList();
    for (final tag in tags) {
      final f = waitInstall.remove(tag);
      final e = entries.where((x) => x.def.tag == tag).firstOrNull;
      if (f == null || e == null || !f.existsSync()) continue;
      try {
        await _installFile(e, f);
      } catch (err) {
        _toast('$err');
      }
    }
  }

  Future<void> install(Entry e) async {
    if (progress.containsKey(e.def.tag)) return;
    setState(() => progress[e.def.tag] = 0);
    // 裏に回っても止まらないように、通知付きで動かし続ける
    channel.invokeMethod('dl_start', {'title': '${e.def.name}をダウンロード中', 'text': '0%'}).catchError((_) {});
    try {
      final f = await _download(e);
      if (_isFront) {
        await _installFile(e, f);
      } else {
        // 裏ではインストール画面を出せないので、戻ってきたら出す
        waitInstall[e.def.tag] = f;
        channel.invokeMethod('dl_done', {
          'title': '${e.def.name}のダウンロード完了',
          'text': 'タップしてインストール',
        }).catchError((_) {});
      }
    } catch (err) {
      _toast('$err');
      if (!_isFront) {
        channel.invokeMethod('dl_done', {
          'title': '${e.def.name}のダウンロード失敗',
          'text': 'ストアを開いて、もう一度押すと続きから取ります',
        }).catchError((_) {});
      }
    } finally {
      if (mounted) setState(() => progress.remove(e.def.tag));
      if (progress.isEmpty) {
        channel.invokeMethod('dl_stop').catchError((_) {});
      } else {
        _notifyProgress(force: true);
      }
    }
  }

  void _toast(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(m)));
  }

  Future<void> openApp(Entry e) async {
    try {
      final ok = await channel.invokeMethod('launch', {'package': e.def.package});
      if (ok != true) _toast('起動できませんでした');
    } catch (_) {
      _toast('起動できませんでした');
    }
  }

  TextStyle get _t => const TextStyle(fontFamily: kMono, color: kTxt, fontSize: 14);

  Future<void> editServer() async {
    final c = TextEditingController(text: server);
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('サーバーのアドレス', style: TextStyle(color: kYellow, fontFamily: kMono, fontSize: 16)),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text(
            'APKは自宅サーバー（test-server）から取ります。\n'
            'ふつうは変えなくて大丈夫です（空にすると元に戻ります）。',
            style: TextStyle(fontSize: 12, color: kMut, fontFamily: kMono),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: c,
            style: _t,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              border: OutlineInputBorder(borderRadius: BorderRadius.zero, borderSide: BorderSide(color: kLine)),
              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.zero, borderSide: BorderSide(color: kLine)),
              hintText: defaultServer,
              hintStyle: TextStyle(color: kMut),
            ),
          ),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('キャンセル', style: TextStyle(color: kMut, fontFamily: kMono))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, c.text.trim()),
              child: const Text('保存', style: TextStyle(color: kCyan, fontFamily: kMono, fontWeight: FontWeight.bold))),
        ],
      ),
    );
    if (v == null) return;
    server = v.isEmpty ? defaultServer : v;
    await prefs?.setString('server', server);
    await load();
  }

  void showNotes(Entry e) {
    final body = e.notes.isEmpty ? '（更新内容の記録なし）' : e.notes;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: kBg,
        shape: const RoundedRectangleBorder(side: BorderSide(color: kLine, width: 2)),
        title: Text('${e.def.name} 更新内容',
            style: const TextStyle(color: kCyan, fontFamily: kMono, fontWeight: FontWeight.bold, fontSize: 16)),
        content: SingleChildScrollView(
          child: Text(body, style: const TextStyle(color: kTxt, fontFamily: kMono, fontSize: 13)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('閉じる', style: TextStyle(color: kYellow, fontFamily: kMono)),
          ),
        ],
      ),
    );
  }

  // カードに出す短い更新内容（ビルド行を除いた先頭2行）
  String _notesPreview(Entry e) {
    final lines = e.notes.split('\n').map((x) => x.trim()).where((x) => x.isNotEmpty && !x.startsWith('ビルド #')).toList();
    return lines.take(2).join('\n');
  }

  void openMenu(Entry e) {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            title: Text(e.def.name, style: const TextStyle(color: kCyan, fontFamily: kMono, fontWeight: FontWeight.bold)),
            subtitle: Text(e.assetName, style: const TextStyle(color: kMut, fontFamily: kMono, fontSize: 12)),
          ),
          if (e.isInstalled)
            ListTile(
              title: const Text('▶ アンインストール', style: TextStyle(color: kRed, fontFamily: kMono)),
              onTap: () {
                Navigator.pop(ctx);
                channel.invokeMethod('uninstall', {'package': e.def.package});
              },
            ),
          ListTile(
            title: const Text('▶ この版を入れ直す', style: TextStyle(color: kTxt, fontFamily: kMono)),
            onTap: () {
              Navigator.pop(ctx);
              install(e);
            },
          ),
        ]),
      ),
    );
  }

  Color _color(String s) {
    final h = s.codeUnits.fold<int>(7, (a, b) => (a * 31 + b) & 0xFFFFFF);
    return HSLColor.fromAHSL(1, (h % 360).toDouble(), 0.6, 0.38).toColor();
  }

  String _size(int b) => b <= 0 ? '' : '${(b / 1048576).toStringAsFixed(1)}MB';

  String _date(DateTime t) {
    final l = t.toLocal();
    return '${l.month}/${l.day} ${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
  }

  Widget card(Entry e) {
    final p = progress[e.def.tag];
    final canTrack = e.def.package.isNotEmpty;
    final sub = [
      if (e.build != null) 'v${e.build}',
      _size(e.size),
      _date(e.time),
    ].where((x) => x.isNotEmpty).join(' ');
    Widget action;
    if (p != null) {
      action = SizedBox(
          width: 96,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            BlockBar(p),
            const SizedBox(height: 4),
            Text('${(p * 100).round()}%', style: const TextStyle(fontSize: 12, color: kGreen, fontFamily: kMono)),
          ]));
    } else if (e.hasUpdate) {
      action = PcBtn('更新', onTap: () => install(e), bg: const Color(0xFFB00000), fg: Colors.white, width: 96);
    } else if (e.isInstalled) {
      action = PcBtn('開く', onTap: () => openApp(e), width: 96);
    } else {
      action = PcBtn(canTrack ? 'インストール' : 'ダウンロード',
          onTap: () => install(e), bg: const Color(0xFF00A8A8), fg: Colors.white, width: 96);
    }
    final String status;
    final Color statusColor;
    if (e.hasUpdate) {
      status = '▲ 更新あり ${e.isInstalled ? '${verLabel(e.installed!['versionName'])} → ' : ''}$sub';
      statusColor = kRed;
    } else if (e.isInstalled) {
      status = '■ 導入済 $sub';
      statusColor = kGreen;
    } else {
      status = '□ $sub';
      statusColor = kMut;
    }
    final focused = e.def.tag == focusTag;
    return Container(
      margin: const EdgeInsets.fromLTRB(10, 0, 10, 8),
      decoration: BoxDecoration(
          color: focused ? const Color(0xFF1A1A00) : null,
          border: Border.all(color: focused ? kYellow : kLine, width: focused ? 2.5 : 1.5)),
      child: InkWell(
        onTap: () => showNotes(e),
        onLongPress: () => openMenu(e),
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Row(children: [
            Container(
              width: 46,
              height: 46,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: _color(e.def.tag),
                border: const Border(
                  top: BorderSide(color: Colors.white70, width: 2),
                  left: BorderSide(color: Colors.white70, width: 2),
                  bottom: BorderSide(color: Color(0xFF333333), width: 2),
                  right: BorderSide(color: Color(0xFF333333), width: 2),
                ),
              ),
              child: Text(e.def.name.characters.first,
                  style: const TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.bold, fontFamily: kMono)),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(e.def.name,
                    style: const TextStyle(fontSize: 16, color: kCyan, fontWeight: FontWeight.bold, fontFamily: kMono)),
                if (e.def.desc.isNotEmpty)
                  Text(e.def.desc,
                      style: const TextStyle(fontSize: 12, color: kTxt, fontFamily: kMono),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                Text(status, style: TextStyle(fontSize: 11, color: statusColor, fontFamily: kMono)),
                if (e.hasUpdate && _notesPreview(e).isNotEmpty)
                  Text(_notesPreview(e),
                      style: const TextStyle(fontSize: 11, color: kYellow, fontFamily: kMono),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis),
              ]),
            ),
            const SizedBox(width: 8),
            action,
          ]),
        ),
      ),
    );
  }

  Widget header(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(10, 14, 10, 6),
        child: Row(children: [
          Text('■ $t', style: const TextStyle(fontSize: 14, color: kYellow, fontWeight: FontWeight.bold, fontFamily: kMono)),
          const SizedBox(width: 8),
          const Expanded(child: Divider(color: kLine, height: 1)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final focus = entries.where((e) => e.def.tag == focusTag).toList();
    final others = entries.where((e) => e.def.tag != focusTag);
    final upd = others.where((e) => e.hasUpdate).toList();
    final inst = others.where((e) => e.isInstalled && !e.hasUpdate).toList();
    final rest = others.where((e) => !e.isInstalled).toList();
    return Scaffold(
      backgroundColor: kBg,
      appBar: AppBar(
        backgroundColor: kBg,
        elevation: 0,
        title: const Text('◆ ストア ◆',
            style: TextStyle(color: kYellow, fontFamily: kMono, fontWeight: FontWeight.bold, fontSize: 18)),
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(2),
          child: Divider(color: kLine, height: 2, thickness: 2),
        ),
        actions: [
          Center(
              child: PcBtn('再読込',
                  onTap: loading
                      ? null
                      : () {
                          setState(() => focusTag = null);
                          load();
                        })),
          const SizedBox(width: 6),
          Center(child: PcBtn('設定', onTap: editServer)),
          const SizedBox(width: 10),
        ],
      ),
      body: RefreshIndicator(
              color: kBg,
              backgroundColor: kCyan,
              onRefresh: load,
              child: ListView(
                controller: _scroll,
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.only(top: 4, bottom: 24),
                children: [
                  if (loading)
                    const Padding(
                      padding: EdgeInsets.fromLTRB(10, 8, 10, 0),
                      child: Text('読み込み中...', style: TextStyle(color: kGreen, fontFamily: kMono, fontSize: 12)),
                    ),
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(error!, style: const TextStyle(color: kRed, fontFamily: kMono)),
                    ),
                  if (focus.isNotEmpty) header('通知のアプリ'),
                  ...focus.map(card),
                  if (upd.isNotEmpty) header('更新あり (${upd.length})'),
                  ...upd.map(card),
                  if (inst.isNotEmpty) header('インストール済み'),
                  ...inst.map(card),
                  if (rest.isNotEmpty) header('未インストール'),
                  ...rest.map(card),
                  if (!loading && error == null && entries.isEmpty)
                    const Padding(
                        padding: EdgeInsets.all(24),
                        child: Text('アプリが見つかりません', style: TextStyle(color: kMut, fontFamily: kMono))),
                ],
              ),
            ),
    );
  }
}

/// 入っているアプリの versionName（1.0.5 など）を、ストアの表記（v5）にそろえる
String verLabel(Object? name) {
  final parts = '${name ?? ''}'.split('.');
  final last = parts.isEmpty ? '' : parts.last;
  return last.isEmpty ? 'v?' : 'v$last';
}
