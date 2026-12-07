import 'package:flutter/material.dart';

// ---- PC-98 風の配色（ストア・音楽プレーヤーと同じ） ----
const String kMono = 'DotGothic16';
const Color kBg = Color(0xFF000000);
const Color kLine = Color(0xFFC8C8C8);
const Color kYellow = Color(0xFFFFE600);
const Color kCyan = Color(0xFF00E5E5);
const Color kGreen = Color(0xFF39FF39);
const Color kRed = Color(0xFFFF4040);
const Color kMagenta = Color(0xFFFF5CFF);
const Color kBlue = Color(0xFF5C8CFF);
const Color kBtn = Color(0xFFB4B4B4);
const Color kTxt = Color(0xFFF2F2F2);
const Color kMut = Color(0xFF9A9A9A);
const Color kSel = Color(0xFF16305A);

/// 立体の縁（白い上左・暗い下右。pressed で逆）
BoxDecoration bevel({Color? fill, bool pressed = false}) {
  const light = Colors.white70;
  const dark = Color(0xFF555555);
  return BoxDecoration(
    color: fill,
    border: Border(
      top: BorderSide(color: pressed ? dark : light, width: 2),
      left: BorderSide(color: pressed ? dark : light, width: 2),
      bottom: BorderSide(color: pressed ? light : dark, width: 2),
      right: BorderSide(color: pressed ? light : dark, width: 2),
    ),
  );
}

/// PC-98 風の立体ボタン。指で押しやすいよう高さは 44 以上
class PcBtn extends StatelessWidget {
  const PcBtn(this.label,
      {super.key, this.onTap, this.bg = kBtn, this.fg = Colors.black, this.width, this.fontSize = 14});
  final String label;
  final VoidCallback? onTap;
  final Color bg;
  final Color fg;
  final double? width;
  final double fontSize;
  @override
  Widget build(BuildContext context) {
    return Material(
      color: onTap == null ? const Color(0xFF555555) : bg,
      child: InkWell(
        onTap: onTap,
        child: Container(
          width: width,
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          alignment: Alignment.center,
          decoration: bevel(),
          child: Text(label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: fg, fontSize: fontSize, fontWeight: FontWeight.bold, fontFamily: kMono)),
        ),
      ),
    );
  }
}

/// ブロックで割合を見せるバー
class BlockBar extends StatelessWidget {
  const BlockBar(this.value, {super.key, this.color = kGreen, this.height = 10});
  final double value;
  final Color color;
  final double height;
  @override
  Widget build(BuildContext context) {
    const n = 16;
    final on = (value.clamp(0.0, 1.0) * n).round();
    return Row(
      children: List.generate(
        n,
        (i) => Expanded(
          child: Container(
            height: height,
            margin: const EdgeInsets.only(right: 2),
            color: i < on ? color : const Color(0xFF2A2A2A),
          ),
        ),
      ),
    );
  }
}

/// 画面上のタイトルバー（シアン地に黒文字）
class PcBar extends StatelessWidget {
  const PcBar({super.key, required this.title, this.leading, this.actions = const <Widget>[], this.sub});
  final Widget title;
  final Widget? leading;
  final List<Widget> actions;
  final Widget? sub;
  @override
  Widget build(BuildContext context) {
    return Container(
      color: kCyan,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: 52,
            child: Row(
              children: [
                leading ?? const SizedBox(width: 12),
                Expanded(child: DefaultTextStyle(
                  style: const TextStyle(
                      color: Colors.black, fontSize: 18, fontWeight: FontWeight.bold, fontFamily: kMono),
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                  child: title,
                )),
                ...actions,
              ],
            ),
          ),
          if (sub != null) sub!,
        ],
      ),
    );
  }
}

class BarIcon extends StatelessWidget {
  const BarIcon(this.icon, {super.key, this.onTap, this.color = Colors.black});
  final IconData icon;
  final VoidCallback? onTap;
  final Color color;
  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: SizedBox(width: 48, height: 52, child: Icon(icon, color: color, size: 26)),
    );
  }
}

Widget pcDialog(BuildContext c, String title, Widget body, List<Widget> actions) {
  return Dialog(
    backgroundColor: kBg,
    insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
    shape: const RoundedRectangleBorder(side: BorderSide(color: kLine, width: 2)),
    child: Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: const TextStyle(color: kCyan, fontSize: 17, fontWeight: FontWeight.bold)),
          const SizedBox(height: 10),
          Flexible(child: SingleChildScrollView(child: body)),
          const SizedBox(height: 14),
          Row(
            children: [
              for (int i = 0; i < actions.length; i++) ...[
                if (i > 0) const SizedBox(width: 10),
                Expanded(child: actions[i]),
              ]
            ],
          ),
        ],
      ),
    ),
  );
}

Future<bool> pcConfirm(BuildContext c, String title, String msg, {String ok = 'OK', bool danger = false}) async {
  final r = await showDialog<bool>(
    context: c,
    builder: (ctx) => pcDialog(
      ctx,
      title,
      Text(msg, style: const TextStyle(color: kTxt, fontSize: 15, height: 1.4)),
      [
        PcBtn('やめる', onTap: () => Navigator.pop(ctx, false)),
        PcBtn(ok, bg: danger ? kRed : kYellow, onTap: () => Navigator.pop(ctx, true)),
      ],
    ),
  );
  return r == true;
}

Future<void> pcAlert(BuildContext c, String title, String msg) async {
  await showDialog<void>(
    context: c,
    builder: (ctx) => pcDialog(
      ctx,
      title,
      Text(msg, style: const TextStyle(color: kTxt, fontSize: 15, height: 1.4)),
      [PcBtn('OK', bg: kYellow, onTap: () => Navigator.pop(ctx))],
    ),
  );
}

Future<String?> pcPrompt(BuildContext c, String title, {String initial = '', String hint = '', String ok = 'OK'}) async {
  final ctl = TextEditingController(text: initial);
  ctl.selection = TextSelection(baseOffset: 0, extentOffset: _stemLen(initial));
  final r = await showDialog<String>(
    context: c,
    builder: (ctx) => pcDialog(
      ctx,
      title,
      TextField(
        controller: ctl,
        autofocus: true,
        style: const TextStyle(color: kTxt, fontSize: 16, fontFamily: kMono),
        cursorColor: kCyan,
        decoration: InputDecoration(
          hintText: hint,
          hintStyle: const TextStyle(color: kMut),
          enabledBorder: const UnderlineInputBorder(borderSide: BorderSide(color: kLine, width: 2)),
          focusedBorder: const UnderlineInputBorder(borderSide: BorderSide(color: kCyan, width: 2)),
        ),
        onSubmitted: (v) => Navigator.pop(ctx, v),
      ),
      [
        PcBtn('やめる', onTap: () => Navigator.pop(ctx)),
        PcBtn(ok, bg: kYellow, onTap: () => Navigator.pop(ctx, ctl.text)),
      ],
    ),
  );
  return r;
}

// 名前変更のとき、拡張子の手前までを選んだ状態にする
int _stemLen(String s) {
  final i = s.lastIndexOf('.');
  return i > 0 ? i : s.length;
}

void pcToast(BuildContext c, String msg) {
  final m = ScaffoldMessenger.of(c);
  m.hideCurrentSnackBar();
  m.showSnackBar(SnackBar(
    content: Text(msg, style: const TextStyle(fontFamily: kMono, color: kTxt, fontSize: 14)),
    backgroundColor: const Color(0xFF262626),
    duration: const Duration(seconds: 3),
    shape: const RoundedRectangleBorder(),
  ));
}

/// 選ぶメニュー（長いリスト向け。大きな行）
Future<T?> pcPick<T>(BuildContext c, String title, List<MapEntry<String, T>> items) {
  return showDialog<T>(
    context: c,
    builder: (ctx) => pcDialog(
      ctx,
      title,
      Column(
        children: [
          for (final it in items)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: SizedBox(width: double.infinity, child: PcBtn(it.key, onTap: () => Navigator.pop(ctx, it.value))),
            ),
        ],
      ),
      [PcBtn('閉じる', onTap: () => Navigator.pop(ctx))],
    ),
  );
}
