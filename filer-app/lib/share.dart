import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'fs.dart';
import 'ui.dart';

/// 設定の「このスマホを共有する」（見せる側＝サブ機で使う）
class ShareSection extends StatefulWidget {
  const ShareSection({super.key});
  @override
  State<ShareSection> createState() => _ShareSectionState();
}

class _ShareSectionState extends State<ShareSection> {
  bool _on = false;
  bool _busy = false;
  String _ip = '';
  String _key = '';
  String _err = '';

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    try {
      final m = await channel.invokeMethod('shareInfo');
      if (m is! Map || !mounted) return;
      setState(() {
        _on = m['running'] == true;
        _ip = '${m['ip'] ?? ''}';
        _key = '${m['key'] ?? ''}';
        _err = '${m['error'] ?? ''}';
      });
    } catch (_) {}
  }

  Future<void> _toggle() async {
    if (!_on) {
      if (await channel.invokeMethod('hasAll') != true) {
        if (mounted) pcToast(context, '「すべてのファイルへのアクセス」を許可してから、もう一度押してください');
        await channel.invokeMethod('requestAll');
        return;
      }
      if (!mounted) return;
      final ok = await pcConfirm(context, 'このスマホを共有する',
          '合言葉を知っている自分の端末から、このスマホのファイルを見る・送る・移動・名前変更・完全な削除ができるようになります。', ok: '共有する');
      if (!ok) return;
    }
    setState(() => _busy = true);
    await channel.invokeMethod(_on ? 'shareStop' : 'shareStart');
    await Future<void>.delayed(const Duration(milliseconds: 800));
    await _read();
    if (mounted) setState(() => _busy = false);
  }

  Widget _value(String label, String v) {
    return InkWell(
      onTap: () async {
        await Clipboard.setData(ClipboardData(text: v));
        if (mounted) pcToast(context, '$labelをコピーしました');
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Text('$label: $v', style: const TextStyle(color: kYellow, fontSize: 18)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('このスマホを共有する（サブ機で使う）', style: TextStyle(color: kCyan, fontSize: 15, fontWeight: FontWeight.bold)),
        const SizedBox(height: 6),
        PcBtn(_on ? '共有中（押すと止める）' : '共有をオンにする', bg: _on ? kGreen : kYellow, onTap: _busy ? null : _toggle),
        if (_on) ...[
          if (_ip.isEmpty)
            const Text('Tailscale をオンにしてください', style: TextStyle(color: kRed, fontSize: 14))
          else
            _value('IP', _ip),
          _value('合言葉', _key),
          const Text('この2つを、見る側の「サブ機」に入れます', style: TextStyle(color: kMut, fontSize: 12)),
        ],
        if (_err.isNotEmpty) Text('始められません: $_err', style: const TextStyle(color: kRed, fontSize: 13)),
      ],
    );
  }
}
