import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'browser.dart';
import 'clean.dart';
import 'cleanscan.dart';
import 'fs.dart';
import 'hot.dart';
import 'jobs.dart';
import 'launch.dart';
import 'ops.dart';
import 'scan.dart';
import 'search.dart';
import 'share.dart';
import 'tabs.dart';
import 'ui.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.black,
    statusBarIconBrightness: Brightness.light,
    systemNavigationBarColor: Colors.black,
    systemNavigationBarIconBrightness: Brightness.light,
  ));
  await Cfg.load();
  await TabsModel.i.load();
  await Launch.load();
  unawaited(cleanTemp());
  runApp(const FilerApp());
}

class FilerApp extends StatelessWidget {
  const FilerApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'ファイルマネージャ',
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
      ),
      navigatorKey: navKey,
      // 裏の転送があるあいだは、どの画面でも下に進み具合を出す
      builder: (context, child) => ValueListenableBuilder<int>(
        valueListenable: Jobs.tick,
        builder: (c, v, w) {
          final mq = MediaQuery.of(c);
          final bar = Jobs.running && mq.viewInsets.bottom == 0;
          return Column(
            children: [
              Expanded(
                child: MediaQuery(
                  data: bar ? mq.removePadding(removeBottom: true) : mq,
                  child: child!,
                ),
              ),
              if (bar) JobBar(),
            ],
          );
        },
      ),
      home: const HomePage(),
    );
  }
}

/// ホームのタイル（立体の枠 + アイコン + 名前 + 容量）
class Tile extends StatelessWidget {
  const Tile({super.key, required this.icon, required this.color, required this.name, required this.sub, this.onTap, this.bar});
  final String icon;
  final Color color;
  final String name;
  final String sub;
  final VoidCallback? onTap;
  final double? bar;
  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Frame98(
        padding: const EdgeInsets.fromLTRB(2, 8, 2, 6),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 60,
              height: 60,
              alignment: Alignment.center,
              child: Px(icon, color: color, size: 40),
            ),
            const SizedBox(height: 8),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(name, maxLines: 1, style: const TextStyle(color: kTxt, fontSize: 15, fontWeight: FontWeight.bold)),
            ),
            const SizedBox(height: 2),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(sub, maxLines: 1, style: const TextStyle(color: kMut, fontSize: 12)),
            ),
            if (bar != null) ...[
              const SizedBox(height: 6),
              BlockBar(bar!, color: bar! > 0.9 ? kRed : kGreen, height: 6),
            ],
          ],
        ),
      ),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  bool _perm = true;
  int _total = 0;
  int _free = 0;
  bool _srvOk = false;
  bool _srvChecked = false;
  int _srvFree = 0;
  int _srvTotal = 0;
  bool _subOk = false;
  bool _subChecked = false;
  String _subErr = '';
  int _subFree = 0;
  int _subTotal = 0;
  Timer? _volTimer;
  String _volSig = '';

  Future<void> _volumes() async {
    final s = WidgetsBinding.instance.lifecycleState;
    if (s != null && s != AppLifecycleState.resumed) return;
    await Cfg.loadVolumes();
    final sig = Cfg.volumes.map((v) => '${v.path}:${v.name}:${v.free}').join('|');
    if (sig != _volSig && mounted) setState(() => _volSig = sig);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Scan.i.addListener(_onScan);
    TabsModel.i.addListener(_onScan);
    Clip.tick.addListener(_onScan);
    Scan.i.loadCache();
    _init();
    _volumes();
    // 抜き差しに気づけるように、ときどき見直す
    _volTimer = Timer.periodic(const Duration(seconds: 3), (_) => _volumes());
  }

  @override
  void dispose() {
    _volTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    Scan.i.removeListener(_onScan);
    TabsModel.i.removeListener(_onScan);
    Clip.tick.removeListener(_onScan);
    super.dispose();
  }

  void _onScan() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _checkPerm();
      _srvCheck();
    }
  }

  /// 他のアプリから「共有」で来たファイルを受け取り、保存先を選んでもらう
  Future<void> _receive() async {
    try {
      final l = await channel.invokeMethod('incoming');
      final items = <FEntry>[
        for (final p in (l as List))
          FEntry(localFs.basename('$p'), '$p', false, File('$p').lengthSync(), 0)
      ];
      if (items.isEmpty) throw FsError('受け取れるファイルがありませんでした');
      Clip.set(localFs, items, false);
    } catch (e) {
      if (!mounted) return;
      await pcAlert(context, '受け取れませんでした', '$e');
      await Launch.close();
    }
  }

  Future<void> _init() async {
    await _checkPerm();
    unawaited(_srvCheck());
    if (Launch.saving) {
      await _receive();
    } else if (Cfg.start == 'server' && mounted) {
      _openServer();
    }
  }

  Future<void> _checkPerm() async {
    var ok = true;
    try {
      ok = (await channel.invokeMethod('hasAll')) == true;
    } catch (_) {}
    if (!mounted) return;
    setState(() => _perm = ok);
    if (ok) {
      unawaited(_storage());
      if (!Scan.i.ready && !Scan.i.scanning) unawaited(Scan.i.run());
    }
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

  Future<void> _subCheck() async {
    if (Cfg.subHost.isEmpty) {
      if (mounted) setState(() => _subChecked = false);
      return;
    }
    try {
      final r = await subFs.loadRoots();
      if (!mounted) return;
      setState(() {
        _subOk = r.isNotEmpty;
        _subChecked = true;
        _subFree = r.isNotEmpty ? r.first.free : 0;
        _subTotal = r.isNotEmpty ? r.first.total : 0;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _subOk = false;
        _subChecked = true;
        _subErr = '$e';
      });
    }
  }

  Future<void> _openSub() async {
    if (Cfg.subHost.isEmpty) {
      await _editSub();
      return;
    }
    if (_subChecked && !_subOk) {
      final r = await pcPick<String>(context, _subErr.isEmpty ? 'サブ機に繋がりません' : _subErr,
          const [MapEntry('もう一度つなぐ', 'retry'), MapEntry('宛先と合言葉を直す', 'edit')]);
      if (r == 'retry') await _subCheck();
      if (r == 'edit') await _editSub();
      return;
    }
    TabsModel.i.openPath(subFs, 'サブ機', '', '');
    await _showTabs();
  }

  Future<void> _editSub() async {
    final host = await pcPrompt(context, 'サブ機のIP（100.で始まる）', initial: Cfg.subHost, hint: 'サブ機の設定画面に出ます', ok: '次へ');
    if (host == null || !mounted) return;
    final key = await pcPrompt(context, 'サブ機の合言葉', initial: Cfg.subKey, ok: '保存');
    if (key == null || !mounted) return;
    Cfg.subHost = host.trim();
    Cfg.subKey = key.trim().toLowerCase();
    await Cfg.save();
    if (mounted) setState(() => _subChecked = false);
    await _subCheck();
  }

  Future<void> _srvCheck() async {
    unawaited(_subCheck());
    try {
      final r = await serverFs.loadRoots();
      if (!mounted) return;
      setState(() {
        _srvOk = r.isNotEmpty;
        _srvChecked = true;
        _srvFree = r.isNotEmpty ? r.first.free : 0;
        _srvTotal = r.isNotEmpty ? r.first.total : 0;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _srvOk = false;
        _srvChecked = true;
      });
    }
  }

  Future<void> _push(Widget w) async {
    final r = await Navigator.push<bool>(context, MaterialPageRoute<bool>(builder: (_) => w));
    if (r == true) unawaited(Scan.i.run());
    unawaited(_storage());
  }

  bool _needPerm() {
    if (_perm) return false;
    pcToast(context, '先に「ファイルへのアクセス」を許可してください');
    return true;
  }

  /// タブの画面を開く（閉じて戻ったら、変更があれば集計し直す）
  Future<void> _showTabs() async {
    if (TabsModel.i.tabs.isEmpty) return;
    await Navigator.push<bool>(context, MaterialPageRoute<bool>(builder: (_) => const TabsPage()));
    if (Changes.dirty) {
      Changes.dirty = false;
      unawaited(Scan.i.run());
    }
    unawaited(_storage());
    unawaited(_srvCheck());
  }

  Future<void> _openLocal(String title, String path) async {
    if (_needPerm()) return;
    TabsModel.i.openPath(localFs, title, path, Cfg.rootOf(path));
    await _showTabs();
  }

  Future<void> _openCat(String title, String key, {bool grid = false}) async {
    if (_needPerm()) return;
    TabsModel.i.openFlat(title, key, grid: grid);
    await _showTabs();
  }

  Future<void> _openServer() async {
    TabsModel.i.openPath(serverFs, 'サーバー', '', '');
    await _showTabs();
  }

  Future<void> _openDrive() async {
    var g = serverFs.gdrive;
    if (g == null) {
      await _srvCheck();
      g = serverFs.gdrive;
    }
    if (!mounted) return;
    if (g == null) {
      await pcAlert(context, 'Googleドライブにつながっていません',
          'サーバーの電源と Tailscale を確認してください。初めて使うときは、サーバーで setup_gdrive.sh を実行します。');
      return;
    }
    TabsModel.i.openPath(serverFs, gdriveName, g.path, '');
    await _showTabs();
  }

  Future<void> _openHot() async {
    final h = await Navigator.push<HotDir>(context, MaterialPageRoute<HotDir>(builder: (_) => const HotPage()));
    if (h == null || !mounted) return;
    TabsModel.i.openPath(serverFs, h.name, h.path, '');
    await _showTabs();
  }

  Future<void> _openClean() async {
    if (_needPerm()) return;
    await Navigator.push<void>(context, MaterialPageRoute<void>(builder: (_) => const CleanPage()));
    if (Changes.dirty) {
      Changes.dirty = false;
      unawaited(Scan.i.run());
    }
    unawaited(_storage());
  }

  Widget _driveTile() {
    final g = _srvOk ? serverFs.gdrive : null;
    final total = g?.total ?? 0;
    final free = g?.free ?? 0;
    return _remoteTile(
      'dns',
      gdriveName,
      !_srvChecked ? kMut : (g != null ? kGreen : kRed),
      !_srvChecked ? '確認中…' : (g == null ? 'つながっていません' : (total > 0 ? '空き ${fmtSize(free)} / ${fmtSize(total)}' : 'つながっています')),
      total > 0 ? (total - free) / total : null,
      _openDrive,
    );
  }

  Future<void> _openPinned(TabSpec t) async {
    if (!t.fs.isServer && _needPerm()) return;
    TabsModel.i.activate(t);
    await _showTabs();
  }

  String _sub(String k) {
    final c = Scan.i.cats[k];
    if (c == null) return Scan.i.scanning ? '集計中…' : '—';
    return '${fmtSize(c.size)} (${c.count})';
  }

  Widget _permBanner() {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(border: Border.all(color: kRed, width: 2)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('ファイルを見るには「すべてのファイルへのアクセス」の許可が必要です。',
              style: TextStyle(color: kTxt, fontSize: 14, height: 1.4)),
          const SizedBox(height: 8),
          PcBtn('許可の設定を開く', bg: kYellow, onTap: () => channel.invokeMethod('requestAll')),
        ],
      ),
    );
  }

  List<Widget> _pinnedSection() {
    final pins = TabsModel.i.pinnedTabs;
    return [
      const Padding(
        padding: EdgeInsets.fromLTRB(2, 0, 2, 6),
        child: Text('ピン留めフォルダ', style: TextStyle(color: kCyan, fontSize: 14, fontWeight: FontWeight.bold)),
      ),
      if (pins.isEmpty)
        const Frame98(
          color: Color(0xFF555555),
          child: Text('まだありません。フォルダを開いて、上のピンのボタンを押すとここに並びます。',
              style: TextStyle(color: kMut, fontSize: 13, height: 1.4)),
        ),
      for (final t in pins)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: InkWell(
            onTap: () => _openPinned(t),
            child: Frame98(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Row(
                children: [
                  Px(t.fs.isServer ? 'dns' : 'push_pin', color: kYellow, size: 24),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(t.label, maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: kTxt, fontSize: 16, fontWeight: FontWeight.bold)),
                        Text(t.pinPath, maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: kMut, fontSize: 11)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      const SizedBox(height: 4),
    ];
  }

  /// 裏の処理の一覧（何か動かしたことがあるときだけ出す）
  Widget _jobsIcon() {
    return ValueListenableBuilder<int>(
      valueListenable: Jobs.tick,
      builder: (c, v, w) => !Jobs.any
          ? const SizedBox.shrink()
          : BarIcon('download', color: Jobs.hasFailed ? kRed : kTxt, onTap: openJobs),
    );
  }

  Widget _tabsIcon() {
    final n = TabsModel.i.tabs.length;
    if (n == 0) return const SizedBox.shrink();
    return InkWell(
      onTap: _showTabs,
      child: SizedBox(
        width: 48,
        height: 52,
        child: Stack(
          alignment: Alignment.center,
          children: [
            const Px('tab', color: kTxt, size: 26),
            Positioned(
              right: 5,
              bottom: 8,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                color: Colors.black,
                child: Text('$n', style: const TextStyle(color: kYellow, fontSize: 12, fontWeight: FontWeight.bold)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _search() async {
    if (_needPerm()) return;
    await _push(const SearchPage());
  }

  /// 貼り付け先を選んで開く（開いた先の「ここに貼付」で実行する）
  Future<void> _pasteTo() async {
    final pins = TabsModel.i.pinnedTabs;
    final items = <MapEntry<String, int>>[
      for (var i = 0; i < pins.length; i++) MapEntry('ピン: ${pins[i].label}', i),
      const MapEntry('ダウンロード', -1),
      const MapEntry('メインストレージ', -2),
      const MapEntry('サーバー', -3),
      if (serverFs.gdrive != null) const MapEntry(gdriveName, -5),
      if (Cfg.subHost.isNotEmpty) const MapEntry('サブ機', -4),
      const MapEntry('ホットフォルダ', -6),
    ];
    // USB などは -10 から下の番号にする
    final vols = List<Volume>.of(Cfg.volumes);
    for (var i = 0; i < vols.length; i++) {
      items.add(MapEntry(vols[i].name, -10 - i));
    }
    final r = await pcPick<int>(context, 'どこに貼り付けますか', items);
    if (r == null || !mounted) return;
    if (r >= 0) {
      await _openPinned(pins[r]);
    } else if (r <= -10) {
      final v = vols[-10 - r];
      await _openLocal(v.name, v.path);
    } else if (r == -1) {
      await _openLocal('ダウンロード', '${Cfg.root}/Download');
    } else if (r == -2) {
      await _openLocal('メインストレージ', Cfg.root);
    } else if (r == -3) {
      await _openServer();
    } else if (r == -6) {
      await _openHot();
    } else if (r == -5) {
      await _openDrive();
    } else {
      await _openSub();
    }
  }

  /// 画面下のファンクションキー風の列
  Widget _keyBar() {
    Widget key(String label, VoidCallback? onTap, {Color bg = kCyan}) => Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 3),
            child: PcBtn(label, onTap: onTap, bg: bg, fontSize: 13),
          ),
        );
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
      decoration: const BoxDecoration(color: kBg, border: Border(top: BorderSide(color: kLine, width: 2))),
      child: Row(
        children: [
          key('検索', _search),
          key('DL', () => _openLocal('ダウンロード', '${Cfg.root}/Download')),
          key('サーバー', _openServer),
          key(Clip.has ? '貼付 ${Clip.items.length}' : '貼付', Clip.has ? _pasteTo : null, bg: kYellow),
        ],
      ),
    );
  }

  Widget _remoteTile(String icon, String name, Color color, String status, double? used, VoidCallback onTap,
      {VoidCallback? onLongPress}) {
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Frame98(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
        child: Column(
          children: [
            Row(
              children: [
                Px(icon, color: color, size: 32),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(name, maxLines: 1, style: const TextStyle(color: kTxt, fontSize: 15, fontWeight: FontWeight.bold)),
                      Text(status, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: color, fontSize: 11)),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            BlockBar(used ?? 0, color: (used ?? 0) > 0.9 ? kRed : kCyan, height: 6),
          ],
        ),
      ),
    );
  }

  /// サーバーとサブ機を横に並べる
  Widget _remoteRow() {
    final set = Cfg.subHost.isNotEmpty;
    return Row(
      children: [
        Expanded(
          child: _remoteTile(
            'dns',
            'サーバー',
            !_srvChecked ? kMut : (_srvOk ? kGreen : kRed),
            !_srvChecked ? '確認中…' : (_srvOk ? '空き ${fmtSize(_srvFree)}' : 'つながりません'),
            _srvOk && _srvTotal > 0 ? (_srvTotal - _srvFree) / _srvTotal : null,
            _openServer,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _remoteTile(
            'phone',
            'サブ機',
            !set || !_subChecked ? kMut : (_subOk ? kGreen : kRed),
            !set ? 'タップして設定' : (!_subChecked ? '確認中…' : (_subOk ? '空き ${fmtSize(_subFree)}' : 'つながりません')),
            set && _subOk && _subTotal > 0 ? (_subTotal - _subFree) / _subTotal : null,
            _openSub,
            onLongPress: _editSub,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final used = _total > 0 ? (_total - _free) / _total : 0.0;
    final pct = (used * 100).round();
    final tiles = <Widget>[
      Tile(
        icon: 'sd_storage',
        color: kCyan,
        name: 'メインストレージ',
        sub: _total > 0 ? '${fmtSize(_total - _free)} / ${fmtSize(_total)}' : '',
        bar: _total > 0 ? used.toDouble() : null,
        onTap: () => _openLocal('メインストレージ', Cfg.root),
      ),
      Tile(
        icon: 'download',
        color: kGreen,
        name: 'ダウンロード',
        sub: _sub('download'),
        onTap: () => _openLocal('ダウンロード', '${Cfg.root}/Download'),
      ),
      Tile(
        icon: 'pie_chart',
        color: kYellow,
        name: 'ストレージ分析',
        sub: _total > 0 ? '$pct% 使用中' : '',
        onTap: () {
          if (_needPerm()) return;
          _push(const AnalysisPage());
        },
      ),
      Tile(icon: 'image', color: kMagenta, name: '画像', sub: _sub('image'), onTap: () => _openCat('画像', 'image', grid: true)),
      Tile(icon: 'music_note', color: kCyan, name: 'オーディオ', sub: _sub('audio'), onTap: () => _openCat('オーディオ', 'audio')),
      Tile(icon: 'movie', color: kRed, name: '動画', sub: _sub('video'), onTap: () => _openCat('動画', 'video')),
      Tile(icon: 'description', color: kBlue, name: 'ドキュメント', sub: _sub('doc'), onTap: () => _openCat('ドキュメント', 'doc')),
      Tile(icon: 'android', color: kGreen, name: 'アプリ', sub: _sub('apk'), onTap: () => _openCat('アプリ（APK）', 'apk')),
      Tile(icon: 'schedule', color: kYellow, name: '新着ファイル', sub: _sub('recent'), onTap: () => _openCat('新着ファイル（7日）', 'recent')),
    ];
    final page = Scaffold(
      backgroundColor: kBg,
      body: SafeArea(
        child: Column(
          children: [
            PcBar(
              leading: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 12),
                child: Px('folder_open', color: kPrompt, size: 26),
              ),
              title: const Text('filer ~'),
              actions: [
                _jobsIcon(),
                _tabsIcon(),
                BarIcon('refresh', onTap: () {
                  unawaited(Scan.i.run());
                  unawaited(_srvCheck());
                  unawaited(_storage());
                }),
                BarIcon('settings', onTap: () async {
                  await Navigator.push<void>(context, MaterialPageRoute<void>(builder: (_) => const SettingsPage()));
                  unawaited(_srvCheck());
                }),
              ],
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(8),
                children: [
                  if (!_perm) _permBanner(),
                  if (Launch.mode != 'main')
                    Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(8),
                      color: kYellow,
                      child: Text(Launch.banner,
                          style: const TextStyle(color: Colors.black, fontSize: 14, fontWeight: FontWeight.bold)),
                    ),
                  _remoteRow(),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(child: _driveTile()),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _remoteTile('folder_open', 'ホット', !_srvChecked ? kMut : (_srvOk ? kGreen : kRed),
                            '入れると自動変換', null, _openHot),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  _remoteTile('delete', '掃除', kYellow, 'ゴミ・重複・種類別の削除・アプリ整理',
                      _total > 0 ? used.toDouble() : null, _openClean),
                  for (final v in Cfg.volumes) ...[
                    const SizedBox(height: 8),
                    _remoteTile('sd_storage', v.name, kYellow, '空き ${fmtSize(v.free)} / ${fmtSize(v.total)}',
                        v.total > 0 ? (v.total - v.free) / v.total : null, () => _openLocal(v.name, v.path)),
                  ],
                  const SizedBox(height: 8),
                  GridView.count(
                    crossAxisCount: 3,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                    childAspectRatio: 0.86,
                    children: tiles,
                  ),
                  const SizedBox(height: 10),
                  ..._pinnedSection(),
                ],
              ),
            ),
            _keyBar(),
          ],
        ),
      ),
    );
    // 転送中に戻るで閉じると止まってしまうので、裏に回す
    return ValueListenableBuilder<int>(
      valueListenable: Jobs.tick,
      builder: (c, v, w) => PopScope(
        canPop: !Jobs.running,
        onPopInvokedWithResult: (didPop, result) {
          if (!didPop) channel.invokeMethod('background');
        },
        child: page,
      ),
    );
  }
}

// ---------------- ストレージ分析 ----------------
class AnalysisPage extends StatefulWidget {
  const AnalysisPage({super.key});
  @override
  State<AnalysisPage> createState() => _AnalysisPageState();
}

class _AnalysisPageState extends State<AnalysisPage> {
  int _total = 0;
  int _free = 0;

  @override
  void initState() {
    super.initState();
    Scan.i.addListener(_on);
    _load();
  }

  @override
  void dispose() {
    Scan.i.removeListener(_on);
    super.dispose();
  }

  void _on() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    try {
      final m = await channel.invokeMethod('storage', {'path': Cfg.root});
      if (m is Map && mounted) {
        setState(() {
          _total = (m['total'] as num?)?.toInt() ?? 0;
          _free = (m['free'] as num?)?.toInt() ?? 0;
        });
      }
    } catch (_) {}
    if (!Scan.i.ready && !Scan.i.scanning) unawaited(Scan.i.run());
  }

  Widget _head(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 16, 4, 6),
        child: Text(t, style: const TextStyle(color: kCyan, fontSize: 15, fontWeight: FontWeight.bold)),
      );

  void _open(String title, String path) {
    Navigator.push<void>(
      context,
      MaterialPageRoute<void>(builder: (_) => BrowserPage(fs: localFs, title: title, startPath: path, rootPath: Cfg.root)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sc = Scan.i;
    final used = _total > 0 ? (_total - _free) / _total : 0.0;
    final dirs = sc.topDirs.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final maxDir = dirs.isEmpty ? 1 : dirs.first.value;
    return Scaffold(
      backgroundColor: kBg,
      body: SafeArea(
        child: Column(
          children: [
            PcBar(
              leading: BarIcon('arrow_back', onTap: () => Navigator.pop(context)),
              title: const Text('ストレージ分析'),
              actions: [BarIcon('refresh', onTap: () => unawaited(sc.run()))],
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(10),
                children: [
                  if (_total > 0) ...[
                    Text('使用中 ${fmtSize(_total - _free)} / ${fmtSize(_total)}   空き ${fmtSize(_free)}',
                        style: const TextStyle(color: kTxt, fontSize: 15)),
                    const SizedBox(height: 6),
                    BlockBar(used.toDouble(), color: used > 0.9 ? kRed : kGreen, height: 14),
                  ],
                  if (sc.scanning)
                    const Padding(
                      padding: EdgeInsets.only(top: 10),
                      child: Text('集計中…（数十秒かかります）', style: TextStyle(color: kYellow, fontSize: 14)),
                    ),
                  _head('種類別'),
                  for (final k in const ['image', 'audio', 'video', 'doc', 'apk'])
                    if (sc.cats[k] != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                  const {'image': '画像', 'audio': 'オーディオ', 'video': '動画', 'doc': 'ドキュメント', 'apk': 'アプリ(APK)'}[k]!,
                                  style: const TextStyle(color: kTxt, fontSize: 15)),
                            ),
                            Text('${fmtSize(sc.cats[k]!.size)} (${sc.cats[k]!.count})',
                                style: const TextStyle(color: kMut, fontSize: 14)),
                          ],
                        ),
                      ),
                  _head('フォルダ別（大きい順）'),
                  if (dirs.isEmpty && !sc.scanning) const Text('データがありません', style: TextStyle(color: kMut, fontSize: 14)),
                  for (final d in dirs.take(25))
                    InkWell(
                      onTap: d.key.startsWith('(') ? null : () => _open(d.key, '${Cfg.root}/${d.key}'),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 7),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(d.key,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(color: d.key.startsWith('(') ? kMut : kYellow, fontSize: 15)),
                                ),
                                Text(fmtSize(d.value), style: const TextStyle(color: kTxt, fontSize: 14)),
                              ],
                            ),
                            const SizedBox(height: 4),
                            BlockBar(d.value / maxDir, color: kCyan, height: 6),
                          ],
                        ),
                      ),
                    ),
                  _head('大きいファイル（50MB以上・上位）'),
                  if (sc.big.isEmpty && !sc.scanning) const Text('ありません', style: TextStyle(color: kMut, fontSize: 14)),
                  for (final e in sc.big)
                    InkWell(
                      onTap: () => _open(localFs.basename(localFs.parent(e.path)), localFs.parent(e.path)),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(e.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kTxt, fontSize: 14)),
                            ),
                            const SizedBox(width: 8),
                            Text(fmtSize(e.size), style: const TextStyle(color: kYellow, fontSize: 14)),
                          ],
                        ),
                      ),
                    ),
                  const SizedBox(height: 14),
                  const Text('※ Android フォルダ（他のアプリのデータ）と . で始まる隠しフォルダは数えていません。',
                      style: TextStyle(color: kMut, fontSize: 12, height: 1.4)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------- 設定 ----------------
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final TextEditingController _url = TextEditingController(text: Cfg.server);
  String _result = '';
  bool _testing = false;

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  Future<void> _saveTest() async {
    var u = _url.text.trim();
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      setState(() => _result = '「http://」から始まる宛先を入れてください');
      return;
    }
    Cfg.server = u;
    await Cfg.save();
    setState(() {
      _testing = true;
      _result = '接続を確認中…';
    });
    try {
      final r = await serverFs.loadRoots();
      if (!mounted) return;
      setState(() => _result = '接続OK（${r.map((e) => e.name).join('・')}）');
    } catch (e) {
      if (!mounted) return;
      setState(() => _result = '$e');
    }
    if (mounted) setState(() => _testing = false);
  }

  Widget _toggle(String label, String note, bool on, ValueChanged<bool> f) {
    return InkWell(
      onTap: () => f(!on),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: const TextStyle(color: kTxt, fontSize: 16)),
                  if (note.isNotEmpty) Text(note, style: const TextStyle(color: kMut, fontSize: 12)),
                ],
              ),
            ),
            Container(
              width: 30,
              height: 30,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: on ? kCyan : kBg, border: Border.all(color: kLine, width: 2)),
              child: on ? const Px('check', color: Colors.black, size: 22) : null,
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: kBg,
      body: SafeArea(
        child: Column(
          children: [
            PcBar(
              leading: BarIcon('arrow_back', onTap: () => Navigator.pop(context)),
              title: const Text('設定'),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(12),
                children: [
                  const Text('サーバーの宛先（Tailscale）', style: TextStyle(color: kCyan, fontSize: 15, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _url,
                    keyboardType: TextInputType.url,
                    style: const TextStyle(color: kTxt, fontSize: 16, fontFamily: kMono),
                    cursorColor: kCyan,
                    decoration: const InputDecoration(
                      enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: kLine, width: 2)),
                      focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: kCyan, width: 2)),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(child: PcBtn('標準に戻す', onTap: () => setState(() => _url.text = defaultServer))),
                      const SizedBox(width: 10),
                      Expanded(child: PcBtn('保存して接続確認', bg: kYellow, onTap: _testing ? null : _saveTest)),
                    ],
                  ),
                  if (_result.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Text(_result,
                          style: TextStyle(color: _result.startsWith('接続OK') ? kGreen : kYellow, fontSize: 14, height: 1.4)),
                    ),
                  const SizedBox(height: 20),
                  const ShareSection(),
                  const SizedBox(height: 12),
                  _toggle('起動したらサーバーを開く', 'Tailscale がオンのとき便利です', Cfg.start == 'server', (v) async {
                    setState(() => Cfg.start = v ? 'server' : 'home');
                    await Cfg.save();
                  }),
                  _toggle('隠しファイルを表示', '「.」で始まるファイル・フォルダ', Cfg.showHidden, (v) async {
                    setState(() => Cfg.showHidden = v);
                    await Cfg.save();
                  }),
                  const SizedBox(height: 20),
                  const Text(
                    'サーバー側は /fm/ という窓口を使います。Tailscale 経由のときだけ通り、削除したものはサーバーの ~/.fm_trash に移ります。',
                    style: TextStyle(color: kMut, fontSize: 12, height: 1.5),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
