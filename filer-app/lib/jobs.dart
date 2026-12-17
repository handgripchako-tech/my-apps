import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import 'fs.dart';
import 'ops.dart';
import 'ui.dart';

/// 画面をまたいで、裏の転送からお知らせや質問を出すための鍵
final GlobalKey<NavigatorState> navKey = GlobalKey<NavigatorState>();

/// 裏で動かすコピー・移動の1件
class Job {
  Job({required this.title, required this.srcFs, required this.srcPaths, required this.run, required this.done});
  final String title;
  final Fs srcFs;
  final List<String> srcPaths;
  final Future<void> Function(Progress p) run;
  final void Function(bool ok, Progress p) done; // ok は中止も失敗もしなかったとき
  final Progress p = Progress();
  String state = '待ち'; // 待ち / 実行中 / 完了 / 中止 / 失敗
  String error = '';
}

/// 裏の転送。1件ずつ順番に動かし、通知に進み具合を出す
class Jobs {
  static final List<Job> _queue = <Job>[];
  static Job? current;
  static bool asking = false; // 選び待ち・入力待ち
  static String askTitle = '同じ名前があります。タップして選んでください';
  static final ValueNotifier<int> tick = ValueNotifier<int>(0);

  static final List<Job> history = <Job>[]; // 終わったもの（新しい順・30件まで）

  static List<Job> get queue => List<Job>.unmodifiable(_queue);
  static bool get any => current != null || _queue.isNotEmpty || history.isNotEmpty;
  static bool get hasFailed => history.any((j) => j.state == '失敗');

  /// 失敗・中止したものを、続きから
  static void retry(Job j) {
    if (!history.remove(j)) return;
    j.p.reset();
    j.state = '待ち';
    j.error = '';
    add(j);
  }

  static void drop(Job j) {
    if (_queue.remove(j)) {
      j.state = '中止';
      history.insert(0, j);
      j.done(false, j.p);
    } else {
      history.remove(j);
    }
    tick.value++;
  }

  static bool get running => current != null;
  static int get waiting => _queue.length;

  static void add(Job j) {
    _queue.add(j);
    tick.value++;
    if (current == null) unawaited(_loop());
  }

  static void cancel() {
    current?.p.cancel = true;
    tick.value++;
  }

  /// 転送に使っている最中のもの（またはその親・中身）なら true
  static bool uses(Fs fs, List<String> paths) {
    for (final j in [if (current != null) current!, ..._queue]) {
      if (!identical(j.srcFs, fs)) continue;
      for (final a in j.srcPaths) {
        for (final b in paths) {
          if (a == b || a.startsWith('$b/') || b.startsWith('$a/')) return true;
        }
      }
    }
    return false;
  }

  static double? fraction(Progress p) {
    if (p.total == 0) return null;
    final f = (p.done + p.part) / p.total;
    if (f <= 0 && p.total == 1) return null; // 1件で量が分からないとき
    return f.clamp(0.0, 1.0);
  }

  static String line(Progress p) => [
        if (p.total > 1) '${p.done} / ${p.total}',
        p.text.replaceAll('\n', ' '),
        if (waiting > 0) '（あと$waiting件待ち）',
      ].join(' ');

  static Future<void> _notify(String method, Map<String, Object> args) async {
    try {
      final stop = await channel.invokeMethod(method, args);
      if (stop == true) cancel();
    } catch (_) {} // 通知が出せなくても転送は続ける
  }

  static Future<void> _loop() async {
    while (_queue.isNotEmpty) {
      final j = _queue.removeAt(0);
      current = j;
      j.state = '実行中';
      tick.value++;
      final p = j.p;
      await _notify('jobStart', {'title': j.title});
      var busy = false;
      final timer = Timer.periodic(const Duration(milliseconds: 700), (_) async {
        tick.value++;
        if (busy) return;
        busy = true;
        final f = fraction(p);
        await _notify('jobUpdate', {
          'title': asking ? askTitle : j.title,
          'text': line(p),
          'percent': f == null ? -1 : (f * 100).round(),
        });
        busy = false;
      });
      String? err;
      try {
        await j.run(p);
      } catch (e) {
        err = e is FileSystemException ? '${e.message} ${e.osError?.message ?? ''}' : '$e';
      }
      timer.cancel();
      final failed = err != null && !p.cancel;
      final result = failed ? '失敗しました' : (p.cancel ? '中止しました' : '終わりました');
      final away = WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed;
      current = null;
      j.state = failed ? '失敗' : (p.cancel ? '中止' : '完了');
      j.error = failed ? err! : '';
      history.insert(0, j);
      if (history.length > 30) history.removeLast();
      tick.value++;
      j.done(err == null && !p.cancel, p);
      await _notify('jobEnd', {
        'title': '${j.title}: $result',
        'text': failed ? err! : '${p.done} / ${p.total}件',
        'show': away || failed,
        'more': _queue.isNotEmpty,
      });
      final c = navKey.currentContext;
      if (c != null && c.mounted) {
        if (failed) {
          unawaited(pcConfirm(c, '失敗しました', '$err\n\n続きからやり直しますか？（あとでも一覧からできます）', ok: 'やり直す')
              .then((yes) {
            if (yes) retry(j);
          }));
        } else {
          pcToast(c, '${j.title}: $result');
        }
      }
    }
  }
}

bool _jobsOpen = false;

/// 転送の一覧を開く
Future<void> openJobs() async {
  final nav = navKey.currentState;
  if (nav == null || _jobsOpen) return;
  _jobsOpen = true;
  await nav.push(MaterialPageRoute<void>(builder: (_) => const JobsPage()));
  _jobsOpen = false;
}

/// 実行中・待ち・終わったものの一覧
class JobsPage extends StatelessWidget {
  const JobsPage({super.key});

  Widget _row(Job j) {
    final color = switch (j.state) {
      '失敗' => kRed,
      '完了' => kPrompt,
      '実行中' => kCyan,
      _ => kYellow,
    };
    final names = j.srcPaths.length == 1
        ? j.srcFs.basename(j.srcPaths.first)
        : '${j.srcFs.basename(j.srcPaths.first)} ほか${j.srcPaths.length - 1}件';
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
      decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: kRule, width: 1))),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('[${j.state}] ${j.title}（${j.srcFs.label}から）', style: TextStyle(color: color, fontSize: 13)),
                Text(names, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kTxt, fontSize: 15)),
                if (j.error.isNotEmpty) Text(j.error, style: const TextStyle(color: kRed, fontSize: 12)),
                if (j.state == '実行中') ...[
                  Text(Jobs.line(j.p), maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kMut, fontSize: 12)),
                  const SizedBox(height: 4),
                  BlockBar(Jobs.fraction(j.p) ?? 0.0, color: kCyan, height: 8),
                ],
              ],
            ),
          ),
          if (j.state == '失敗' || j.state == '中止') PcBtn('やり直す', bg: kYellow, onTap: () => Jobs.retry(j), fontSize: 12),
          if (j.state == '実行中') PcBtn('中止', bg: kRed, onTap: Jobs.cancel, fontSize: 12),
          if (j.state != '実行中') PcBtn('消す', onTap: () => Jobs.drop(j), fontSize: 12),
        ],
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
            PcBar(leading: BarIcon('arrow_back', onTap: () => Navigator.pop(context)), title: const Text('jobs')),
            Expanded(
              child: ValueListenableBuilder<int>(
                valueListenable: Jobs.tick,
                builder: (c, v, w) {
                  final l = [if (Jobs.current != null) Jobs.current!, ...Jobs.queue, ...Jobs.history];
                  if (l.isEmpty) {
                    return const Center(child: Text('ありません', style: TextStyle(color: kMut)));
                  }
                  return ListView(children: [for (final j in l) _row(j)]);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 同じ名前があるときに聞く
Future<ClashAnswer> askClash(BuildContext context, Fs dst, String dir, String name, bool canOverwrite) async {
  var all = false;
  final r = await showDialog<Clash>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => PopScope(
      canPop: false,
      child: StatefulBuilder(builder: (ctx, set) {
        Widget b(String label, Clash how, Color bg) => Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: PcBtn(label, bg: bg, onTap: () => Navigator.pop(ctx, how)),
            );
        return pcDialog(
          ctx,
          '同じ名前があります',
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(name, style: const TextStyle(color: kTxt, fontSize: 15)),
              const SizedBox(height: 12),
              b('両方残す（番号を付ける）', Clash.both, kCyan),
              if (canOverwrite) b('上書きする', Clash.overwrite, kRed),
              b('飛ばす', Clash.skip, kYellow),
              if (canOverwrite)
                Padding(
                  padding: const EdgeInsets.only(top: 4, bottom: 6),
                  child: Text('上書きすると、古いほうは: ${dst.deleteNoteFor(dst.join(dir, name))}',
                      style: const TextStyle(color: kMut, fontSize: 12)),
                ),
              PcBtn(all ? '■ 残りも同じにする' : '□ 残りも同じにする', onTap: () => set(() => all = !all)),
            ],
          ),
          [PcBtn('中止', onTap: () => Navigator.pop(ctx, Clash.stop))],
        );
      }),
    ),
  );
  return ClashAnswer(r ?? Clash.stop, all);
}

/// 裏の転送で同じ名前があったとき
Future<ClashAnswer> askClashAnywhere(Fs dst, String dir, String name, bool canOverwrite) async {
  final c = navKey.currentContext;
  if (c == null) return const ClashAnswer(Clash.stop);
  Jobs.askTitle = '同じ名前があります。タップして選んでください';
  Jobs.asking = true;
  try {
    return await askClash(c, dst, dir, name, canOverwrite);
  } finally {
    Jobs.asking = false;
  }
}

/// 画面の下に出る、裏の転送の帯
class JobBar extends StatelessWidget {
  const JobBar({super.key});
  @override
  Widget build(BuildContext context) {
    final j = Jobs.current;
    if (j == null) return const SizedBox.shrink();
    return Material(
      color: kBg,
      child: SafeArea(
        top: false,
        child: Container(
          padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
          decoration: const BoxDecoration(border: Border(top: BorderSide(color: kCyan, width: 1))),
          child: Row(
            children: [
              Expanded(
                child: InkWell(onTap: openJobs, child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('${j.title}  ${Jobs.line(j.p)}',
                        maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kTxt, fontSize: 12)),
                    const SizedBox(height: 4),
                    BlockBar(Jobs.fraction(j.p) ?? 0.0, color: kCyan, height: 8),
                  ],
                )),
              ),
              const SizedBox(width: 8),
              PcBtn(j.p.cancel ? '中止中' : '中止', onTap: Jobs.cancel),
            ],
          ),
        ),
      ),
    );
  }
}
